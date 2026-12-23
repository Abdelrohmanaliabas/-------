import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import '../../core/utils/app_exceptions.dart';
import '../../domain/models/song.dart';
import '../mock/sample_music_data.dart';
import 'audio_streaming_proxy.dart';
import 'download_service.dart';
import 'media_item_factory.dart';
import 'playback_attempt_tracker.dart';
import 'notification_permission.dart';
import 'offline_store.dart';
import 'listening_history_service.dart';
import 'mood_engine.dart';
import 'song_audio_resolver.dart';

class AudioPlayerService {
  final AudioPlayer _player = AudioPlayer();

  /// Source of the last resolved stream (youtube, albumaty, soundcloud, local...).
  /// Recorded so the offline copy knows what it is saving.
  String _lastResolvedSource = 'stream';

  /// The player holds a playlist, not a single source. That is what gives the
  /// lock screen and the notification shade previous/next buttons at all: the
  /// operating system only offers skip when the player has a sequence.
  ///
  /// The playlist starts at [_playlistBase] in [_queue] and currently holds
  /// [_appended] items, so playlist item j is queue item
  /// `_playlistBase + j`. Tracks are appended just ahead of playback, which is
  /// also how the radio continuation keeps the shade supplied.
  int _playlistBase = 0;
  int _appended = 0;
  bool _appending = false;

  /// When the queue ends, keep going with something from the same artist or the
  /// same family of music instead of stopping or jumping to something unrelated.
  bool radioAutoplay = true;
  bool _radioLoading = false;

  List<Song> _queue = [];
  int _currentIndex = -1;

  final _currentSongController = StreamController<Song?>.broadcast();
  final _errorController = StreamController<String>.broadcast();

  /// A track that cannot be played must fail, not retry forever.
  static final PlaybackAttemptTracker _attempts = PlaybackAttemptTracker();
  final _queueController = StreamController<List<Song>>.broadcast();

  AudioPlayerService() {
    _initAudioSession();
    _initSubscriptions();
  }

  Future<void> _initAudioSession() async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS)) {
      return;
    }
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          switch (event.type) {
            case AudioInterruptionType.duck:
              _player.setVolume(0.5);
              break;
            case AudioInterruptionType.pause:
            case AudioInterruptionType.unknown:
              _player.pause();
              break;
          }
        } else {
          switch (event.type) {
            case AudioInterruptionType.duck:
              _player.setVolume(1.0);
              break;
            case AudioInterruptionType.pause:
              _player.play();
              break;
            case AudioInterruptionType.unknown:
              break;
          }
        }
      });
      session.becomingNoisyEventStream.listen((_) {
        _player.pause();
      });
    } catch (e) {
      debugPrint('AudioSession init error: $e');
    }
  }

  AudioPlayer get player => _player;
  List<Song> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  Song? get currentSong =>
      (_currentIndex >= 0 && _currentIndex < _queue.length) ? _queue[_currentIndex] : null;

  Stream<Song?> get currentSongStream => _currentSongController.stream;
  Stream<String> get errorStream => _errorController.stream;
  Stream<List<Song>> get queueStream => _queueController.stream;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration> get bufferedPositionStream => _player.bufferedPositionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<bool> get playingStream => _player.playingStream;
  Stream<LoopMode> get loopModeStream => _player.loopModeStream;
  Stream<bool> get shuffleModeEnabledStream => _player.shuffleModeEnabledStream;

  void _initSubscriptions() {
    _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed) {
        final pos = _player.position;
        final dur = _player.duration;
        // Prevent false completion events from native Windows player during load or errors
        if (dur == null || dur.inSeconds <= 5 || pos.inSeconds < (dur.inSeconds - 4)) {
          return;
        }
        if (_currentIndex >= 0 && _currentIndex < _queue.length) {
          ListeningHistoryService.recordSongCompleted(_queue[_currentIndex]);
        }
        if (_player.loopMode == LoopMode.one) {
          _player.seek(Duration.zero);
          _player.play();
        } else if (_currentIndex < _queue.length - 1) {
          skipToNext();
        } else if (_player.loopMode == LoopMode.all && _queue.isNotEmpty) {
          skipToIndex(0);
        } else {
          unawaited(_continueWithRadio());
        }
      }
    });

    // The player advances the playlist itself, so this is where the app learns
    // which track is actually playing - including when the notification's next
    // button did it.
    _player.currentIndexStream.listen((playlistIndex) {
      if (playlistIndex == null) return;
      final queueIndex = _playlistBase + playlistIndex;
      if (queueIndex == _currentIndex) return;
      if (queueIndex < 0 || queueIndex >= _queue.length) return;
      _currentIndex = queueIndex;
      final song = _queue[queueIndex];
      _currentSongController.add(song);
      _queueController.add(_queue);
      ListeningHistoryService.recordSongPlayed(song);
      unawaited(NotificationPermission.ensureWhenPlaying());
      unawaited(DownloadService().autoSavePlayed(song, source: _lastResolvedSource));
      unawaited(_ensureAhead());
    });

    _player.positionStream.listen((pos) {
      final dur = _player.duration;
      if (dur != null && dur.inSeconds > 30 && pos.inSeconds >= (dur.inSeconds * 0.70)) {
        if (_currentIndex >= 0 && _currentIndex < _queue.length) {
          ListeningHistoryService.recordSongCompleted(_queue[_currentIndex]);
        }
      }
    });
  }

  Future<AudioSource> _createAudioSource(Song song, {bool isFallback = false}) async {
    if (!_attempts.canAttempt(song.id)) {
      final message = 'تعذر تشغيل "${song.title}" بعد عدة محاولات. '
          'قد يكون المقطع غير متاح أو محذوفًا من المصدر.';
      debugPrint('Playback budget exhausted for "${song.title}"');
      _errorController.add(message);
      throw AudioPlayerException(message: message);
    }
    // 1. Check if song has an existing offline file on device (skip if this is a fallback attempt)
    if (!isFallback) {
      final offlinePath = await DownloadService.findOfflinePathForSong(song);
      if (offlinePath != null && File(offlinePath).existsSync()) {
        debugPrint('⚡ Playing local offline file: $offlinePath');
        final localSong = song.copyWith(
          localFilePath: offlinePath,
          isDownloaded: true,
        );
        return AudioSource.uri(
          Uri.file(offlinePath),
          tag: _buildMediaItem(localSong),
        );
      }
    }

    if (isFallback) {
      SongAudioResolver.clearCache(song);
    }

    // 2. Resolve audio info (videoId, url, duration) via YouTube
    final resolvedAudio = await SongAudioResolver.resolveAudio(
      song,
      forceFresh: isFallback,
      isFallback: isFallback,
    );
    final enrichedSong = song.copyWith(
      audioUrl: resolvedAudio.url,
      duration: (resolvedAudio.duration != null && resolvedAudio.duration!.inSeconds > 0)
          ? resolvedAudio.duration!
          : song.duration,
    );

    _lastResolvedSource = resolvedAudio.source;

    // Update queue element so UI slider & mini-player reflect real duration
    final qIndex = (_currentIndex >= 0 && _currentIndex < _queue.length && _queue[_currentIndex].id == song.id)
        ? _currentIndex
        : _queue.indexWhere((s) => s.id == song.id);
    if (qIndex != -1) {
      _queue[qIndex] = enrichedSong;
      if (_currentIndex == qIndex) {
        _currentSongController.add(enrichedSong);
      }
    }

    // 3. Direct Full Stream / CDN (Albumaty full MP3, SoundCloud, direct full URLs)
    // Plays instantly without proxy, without YouTube, and without 403 Forbidden!
    if (resolvedAudio.url.isNotEmpty &&
        (resolvedAudio.source == 'albumaty' ||
            resolvedAudio.source == 'soundcloud_full' ||
            resolvedAudio.source == 'direct_full' ||
            resolvedAudio.source == 'direct_cdn' ||
            resolvedAudio.source == 'direct_url' ||
            resolvedAudio.videoId == null)) {
      debugPrint('▶️ Playing direct full stream URL for "${song.title}": ${resolvedAudio.url}');
      return AudioSource.uri(
        Uri.parse(resolvedAudio.url),
        tag: _buildMediaItem(enrichedSong),
      );
    }

    // 4. Determine the YouTube video ID to route through local proxy.
    //    Priority: videoId from resolver → yt_ song id prefix → direct url fallback
    String? ytVideoIdStr;
    if (resolvedAudio.videoId != null) {
      ytVideoIdStr = resolvedAudio.videoId!.value;
    } else if (song.id.startsWith('yt_')) {
      ytVideoIdStr = song.id.substring(3);
    }

    String playbackUrl;
    if (ytVideoIdStr != null && ytVideoIdStr.isNotEmpty) {
      // Start proxy server if not already running
      await AudioStreamingProxy.ensureStarted();

      // PRE-LOAD the stream manifest into the proxy cache BEFORE ExoPlayer connects.
      bool preloaded = await AudioStreamingProxy.preloadStream(ytVideoIdStr);
      if (!preloaded) {
        _attempts.recordFailure(song.id, videoId: ytVideoIdStr);
        debugPrint('Preload failed for "$ytVideoIdStr" on "${song.title}" '
            '(${_attempts.attemptsFor(song.id)}/${_attempts.maxAttempts} attempts used)');
      }
      if (!preloaded && !isFallback) {
        debugPrint('⚠️ Preload failed for $ytVideoIdStr; attempting fresh fallback search for "${song.title}"…');
        try {
          final fallbackAudio = await SongAudioResolver.resolveAudio(
            song,
            forceFresh: true,
            isFallback: true,
          );
          if (fallbackAudio.url.isNotEmpty &&
              (fallbackAudio.source == 'soundcloud_full' ||
                  fallbackAudio.source == 'direct_full' ||
                  fallbackAudio.source == 'direct_cdn' ||
                  fallbackAudio.source == 'itunes_cdn')) {
            return AudioSource.uri(
              Uri.parse(fallbackAudio.url),
              tag: _buildMediaItem(enrichedSong),
            );
          }
          if (fallbackAudio.videoId != null) {
            final candidate = fallbackAudio.videoId!.value;
            if (_attempts.hasFailed(song.id, candidate)) {
              // A fresh search that hands back the id we just rejected is not a
              // fallback, it is the same failure again.
              debugPrint('Fallback search returned the unavailable id $candidate; ignoring it.');
            } else {
              ytVideoIdStr = candidate;
              preloaded = await AudioStreamingProxy.preloadStream(ytVideoIdStr);
              if (!preloaded) {
                _attempts.recordFailure(song.id, videoId: ytVideoIdStr);
              }
            }
          }
        } catch (e) {
          debugPrint('Fallback search error: $e');
        }
      }

      if (ytVideoIdStr != null && ytVideoIdStr.isNotEmpty) {
        playbackUrl = AudioStreamingProxy.getStreamUrl(ytVideoIdStr);
        debugPrint('🔀 Routing "${song.title}" via local streaming proxy (videoId: $ytVideoIdStr)');
      } else if (song.audioUrl.isNotEmpty &&
          (song.audioUrl.startsWith('http://') || song.audioUrl.startsWith('https://'))) {
        playbackUrl = song.audioUrl;
        debugPrint('▶️ Direct fallback to song.audioUrl for "${song.title}": $playbackUrl');
      } else {
        throw Exception('تعذّر تحميل بيانات البث لـ "${song.title}"');
      }
    } else {
      playbackUrl = resolvedAudio.url;
      debugPrint('▶️ Playing direct URL for "${song.title}": $playbackUrl');
    }

    return AudioSource.uri(
      Uri.parse(playbackUrl),
      tag: _buildMediaItem(enrichedSong),
    );
  }

  /// Metadata for the lock screen and the notification shade. The saved cover is
  /// preferred so the artwork survives losing the network.
  MediaItem _buildMediaItem(Song song) {
    return MediaItemFactory.forSong(
      song,
      localArtworkPath: OfflineStore.instance.cachedArtworkPathSync(song.id),
    );
  }

  /// Starts the current queue position as a one-item playlist, then keeps that
  /// playlist fed just ahead of playback.
  Future<void> _loadAndPlayCurrentSong() async {
    if (_currentIndex < 0 || _currentIndex >= _queue.length) return;
    final song = _queue[_currentIndex];
    _currentSongController.add(song);
    ListeningHistoryService.recordSongPlayed(song);
    // A deliberate play deserves a fresh budget; the retries inside this one
    // call are what the budget counts.
    _attempts.reset(song.id);

    try {
      await _player.stop();
    } catch (_) {}

    try {
      final source = await _createAudioSource(song, isFallback: false);
      _playlistBase = _currentIndex;
      _appended = 1;
      await _player.setAudioSources([source], initialPosition: Duration.zero);
      await _player.play();

      // The first track he plays is the moment to ask for the notification
      // permission: the controls he is about to need.
      unawaited(NotificationPermission.ensureWhenPlaying());

      // Every track he actually plays is kept on the device, so the songs in his
      // ears today are the ones that work with no network tomorrow.
      unawaited(DownloadService().autoSavePlayed(song, source: _lastResolvedSource));

      unawaited(_ensureAhead());
      _preloadNextSong();
    } catch (e) {
      if (e.toString().contains('interrupted') || e.toString().contains('abort')) {
        debugPrint('Playback loading superseded by new track request.');
        return;
      }
      debugPrint('Playback error for "${song.title}": $e — attempting fallback resolve…');
      // If an offline file was corrupted, delete it so playback can stream online
      final offlinePath = await DownloadService.findOfflinePathForSong(song);
      if (offlinePath != null) {
        try {
          File(offlinePath).deleteSync();
        } catch (_) {}
      }
      SongAudioResolver.clearCache(song);
      if (song.id.startsWith('yt_')) {
        AudioStreamingProxy.evictCache(song.id.substring(3));
      }
      try {
        final fallbackSource = await _createAudioSource(song, isFallback: true);
        _playlistBase = _currentIndex;
        _appended = 1;
        await _player.setAudioSources([fallbackSource], initialPosition: Duration.zero);
        await _player.play();
        unawaited(_ensureAhead());
        _preloadNextSong();
      } catch (fallbackErr) {
        if (fallbackErr.toString().contains('interrupted') ||
            fallbackErr.toString().contains('abort')) {
          return;
        }
        debugPrint('Fallback also failed for "${song.title}": $fallbackErr');
        _errorController.add('تعذر تشغيل "${song.title}". '
            'جرّب أغنية أخرى أو تحقق من الاتصال.');
      }
    }
  }

  /// Appends the next queue track to the playlist before it is needed, so the
  /// player can advance on its own and the notification has a next button.
  ///
  /// One track of runway, and guarded: resolving is a network round trip, and
  /// two overlapping runs would append the same track twice.
  Future<void> _ensureAhead() async {
    if (_appending) return;
    _appending = true;
    try {
      while (true) {
        final nextQueueIndex = _playlistBase + _appended;
        if (_currentIndex < 0) return;
        if (nextQueueIndex >= _queue.length) return;
        if (nextQueueIndex > _currentIndex + 1) return;
        final nextSong = _queue[nextQueueIndex];
        final source = await _createAudioSource(nextSong);
        if (_playlistBase + _appended != nextQueueIndex) return;
        await _player.addAudioSource(source);
        _appended++;
        if (nextQueueIndex > _currentIndex) return;
      }
    } catch (e) {
      debugPrint('Preparing the next track failed: $e');
    } finally {
      _appending = false;
    }
  }

  void _preloadNextSong() {
    if (_currentIndex + 1 < _queue.length) {
      final nextSong = _queue[_currentIndex + 1];
      // Resolve audio metadata AND pre-load the proxy stream in background
      // so the next track starts instantly when the user skips
      unawaited(SongAudioResolver.resolveAudio(nextSong).then((info) {
        final videoId = info.videoId?.value ??
            (nextSong.id.startsWith('yt_') ? nextSong.id.substring(3) : null);
        if (videoId != null && videoId.isNotEmpty) {
          AudioStreamingProxy.ensureStarted().then((_) {
            AudioStreamingProxy.preloadStream(videoId);
          });
        }
      }, onError: (_) {}));
    }
  }

  Future<void> playSong(Song song, {List<Song>? playlist}) async {
    List<Song> list;
    if (playlist != null && playlist.isNotEmpty) {
      list = List.from(playlist);
    } else {
      final sampleRemaining = SampleMusicData.songs.where((s) => s.id != song.id).toList();
      list = [song, ...sampleRemaining];
    }
    int index = list.indexWhere((s) => s.id == song.id);
    if (index == -1) {
      index = list.indexWhere((s) =>
          s.title.trim().toLowerCase() == song.title.trim().toLowerCase());
    }
    await playPlaylist(list, initialIndex: index >= 0 ? index : 0);
  }

  Future<void> playPlaylist(List<Song> songs, {int initialIndex = 0}) async {
    if (songs.isEmpty) return;

    await AudioStreamingProxy.ensureStarted();
    AudioStreamingProxy.registerSongs(songs);

    _queue = List.from(songs);
    _currentIndex = (initialIndex >= 0 && initialIndex < songs.length) ? initialIndex : 0;
    _queueController.add(_queue);

    await _loadAndPlayCurrentSong();
  }

  Future<void> play() async {
    await _player.play();
  }

  Future<void> pause() async {
    await _player.pause();
  }

  Future<void> playOrPause() async {
    if (_player.playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
  }

  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  Future<void> skipToNext() async {
    if (_queue.isEmpty) return;
    // Already in the playlist: let the player move, so the notification, the
    // lock screen and the app all stay on the same track.
    if (_currentIndex + 1 < _playlistBase + _appended) {
      await _player.seekToNext();
      return;
    }
    if (_currentIndex < _queue.length - 1) {
      await skipToIndex(_currentIndex + 1);
      return;
    }
    if (_player.loopMode == LoopMode.all) {
      await skipToIndex(0);
      return;
    }
    await _continueWithRadio();
  }

  Future<void> skipToPrevious() async {
    if (_queue.isEmpty) return;
    if (_player.position.inSeconds > 3) {
      await _player.seek(Duration.zero);
      return;
    }
    if (_currentIndex - 1 >= _playlistBase) {
      await _player.seekToPrevious();
      return;
    }
    int prevIdx;
    if (_currentIndex > 0) {
      prevIdx = _currentIndex - 1;
    } else if (_player.loopMode == LoopMode.all || _queue.length > 1) {
      prevIdx = _queue.length - 1;
    } else {
      return;
    }
    await skipToIndex(prevIdx);
  }

  Future<void> skipToIndex(int index) async {
    if (index >= 0 && index < _queue.length) {
      _currentIndex = index;
      _queueController.add(_queue);
      await _loadAndPlayCurrentSong();
    }
  }

  Future<void> toggleShuffle() async {
    final enable = !_player.shuffleModeEnabled;
    if (enable) {
      await _player.shuffle();
    }
    await _player.setShuffleModeEnabled(enable);
  }

  Future<void> toggleLoopMode() async {
    final current = _player.loopMode;
    LoopMode next;
    switch (current) {
      case LoopMode.off:
        next = LoopMode.all;
        break;
      case LoopMode.all:
        next = LoopMode.one;
        break;
      case LoopMode.one:
        next = LoopMode.off;
        break;
    }
    await _player.setLoopMode(next);
  }

  Stream<double> get volumeStream => _player.volumeStream;
  double get volume => _player.volume;
  Future<void> setVolume(double val) async => _player.setVolume(val.clamp(0.0, 1.0));

  void setQueue(List<Song> newQueue, {int? currentIndex}) {
    final playingId = currentSong?.id;
    _queue = List.from(newQueue);
    AudioStreamingProxy.registerSongs(_queue);
    final found = playingId == null ? -1 : _queue.indexWhere((s) => s.id == playingId);
    if (found >= 0) {
      _currentIndex = found;
    } else if (currentIndex != null && currentIndex >= 0 && currentIndex < _queue.length) {
      _currentIndex = currentIndex;
    }
    _queueController.add(_queue);
    // The playlist has to mirror the queue it now belongs to: keep the track
    // that is playing and drop the rest, then let the runway refill from the new
    // queue. Removing items ahead of the current one does not interrupt it.
    _playlistBase = _currentIndex;
    unawaited(_trimPlaylistToCurrent());
  }

  /// Drops every playlist item after the one playing, so the playlist can be
  /// refilled from a queue that has just changed underneath it.
  Future<void> _trimPlaylistToCurrent() async {
    while (_appended > 1) {
      try {
        await _player.removeAudioSourceAt(_appended - 1);
      } catch (_) {
        break;
      }
      _appended--;
    }
    await _ensureAhead();
  }

  void addToQueue(Song song) {
    _queue.add(song);
    AudioStreamingProxy.registerSongs([song]);
    _player.addAudioSource(
      AudioSource.uri(
        Uri.parse(AudioStreamingProxy.getSongStreamUrl(song)),
        tag: _buildMediaItem(song),
      ),
    );
    // It went into the playlist, so the bookkeeping has to count it - otherwise
    // the runway would append the same track a second time.
    if (_queue.length - 1 == _playlistBase + _appended) {
      _appended++;
    }
    _queueController.add(_queue);
  }

  void removeFromQueue(int index) {
    if (index >= 0 && index < _queue.length) {
      _queue.removeAt(index);
      final playlistIndex = index - _playlistBase;
      if (playlistIndex >= 0 && playlistIndex < _appended) {
        _player.removeAudioSourceAt(playlistIndex);
        _appended--;
      }
      if (_currentIndex >= _queue.length) {
        _currentIndex = _queue.length - 1;
      }
      _queueController.add(_queue);
      if (_currentIndex >= 0 && _currentIndex < _queue.length) {
        _currentSongController.add(_queue[_currentIndex]);
      } else {
        _currentSongController.add(null);
      }
    }
  }

  /// Builds and plays a same-vibe continuation for the track that just ended.
  ///
  /// The candidate pool is what the device already knows: the offline library,
  /// his recent and completed history, and the curated catalogue. Ranking lives
  /// in MoodEngine - same artist, same maqam or genre, artists he finishes songs
  /// from, and tracks that have followed this one before.
  Future<void> _continueWithRadio() async {
    if (!radioAutoplay || _radioLoading) return;
    final seed = currentSong;
    if (seed == null) return;
    _radioLoading = true;
    try {
      final pool = <Song>[];
      final seen = <String>{};
      for (final song in await DownloadService().getDownloadedSongs()) {
        if (seen.add(song.id)) pool.add(song);
      }
      for (final song in await ListeningHistoryService.getCompletedSongs(limit: 30)) {
        if (seen.add(song.id)) pool.add(song);
      }
      for (final song in await ListeningHistoryService.getRecentlyPlayed(limit: 30)) {
        if (seen.add(song.id)) pool.add(song);
      }
      for (final song in SampleMusicData.songs) {
        if (seen.add(song.id)) pool.add(song);
      }
      if (pool.isEmpty) return;

      final signals = MoodSignals.fromHistory(
        completed: await ListeningHistoryService.getCompletedSongs(limit: 30),
        recent: await ListeningHistoryService.getRecentlyPlayed(limit: 30),
        favoriteIds: const <String>{},
      );
      final next = const MoodEngine().rank(
        seed: seed,
        pool: pool,
        signals: signals,
        limit: 10,
      );
      if (next.isEmpty) return;
      final firstNewIndex = _queue.length;
      for (final song in next) {
        if (!_queue.any((s) => s.id == song.id)) _queue.add(song);
      }
      _queueController.add(_queue);
      if (_queue.length == firstNewIndex) return;
      // Hand the new track to the playlist and play it. It becomes the next
      // item in the shade too, so the controls never point at a finished track.
      await skipToIndex(firstNewIndex);
    } catch (e) {
      debugPrint('Radio continuation failed: $e');
    } finally {
      _radioLoading = false;
    }
  }

  void setRadioAutoplay(bool enabled) {
    radioAutoplay = enabled;
  }

  Future<void> stop() async {
    await _player.stop();
    _currentSongController.add(null);
  }

  Future<void> dispose() async {
    await _errorController.close();
    await _player.dispose();
    await _currentSongController.close();
    await _queueController.close();
  }
}
