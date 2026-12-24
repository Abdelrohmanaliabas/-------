import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../../domain/models/song.dart';
import 'albumaty_service.dart';
import 'audio_file_validator.dart';
import 'audio_resolution_race.dart';
import 'audio_streaming_proxy.dart';
import 'audio_url_guard.dart';
import 'resolved_audio_info.dart';
import 'source_memory.dart';

export 'resolved_audio_info.dart';

class _CachedStream {
  final String url;
  final Duration? duration;
  final DateTime cachedAt;
  final String source;
  final VideoId? videoId;

  _CachedStream({
    required this.url,
    this.duration,
    required this.cachedAt,
    required this.source,
    this.videoId,
  });

  bool get isExpired {
    // Re-resolve YouTube streams after 2.5 hours to avoid expired tokens
    return DateTime.now().difference(cachedAt).inMinutes >= 150;
  }
}

/// Resolves audio streams.
///
/// The cheap, synchronous answers come first: a local file, a direct full URL
/// the catalogue already gave us, a memory cache hit, a `yt_` id. Everything
/// else is a race, because the sources are independent and the app used to pay
/// for all of them in series.
///
/// Measured against his log, one track spent roughly 40 seconds before any
/// audio came out: Albumaty timed out after 4s, SoundCloud after 4s, an
/// InnerTube preload after 15s, then the proxy burned two more 15s manifests
/// before the direct MP3 that had been available at the start was played. The
/// race below starts all of them together and takes the first result that can
/// actually be played.
class SongAudioResolver {
  SongAudioResolver._();

  static YoutubeExplode? _ytExplode;
  static YoutubeExplode get yt => _ytExplode ??= YoutubeExplode();

  static final Map<String, _CachedStream> _cache = {};

  // Deadlines. Each is a few times a healthy round trip, so a working source
  // never hits it and a dead one stops holding up the track.

  /// Albumaty answers in two page fetches (singer page, then song page).
  static const Duration albumatyDeadline = Duration(milliseconds: 2500);

  /// SoundCloud is a search plus a transcoding lookup; the client id is cached.
  static const Duration soundCloudDeadline = Duration(milliseconds: 2500);

  /// InnerTube is one JSON POST.
  static const Duration innerTubeDeadline = Duration(milliseconds: 2000);

  /// youtube_explode search, the last-resort id finder.
  static const Duration youtubeSearchDeadline = Duration(milliseconds: 2500);

  /// How long a video id waits for a direct URL to beat it.
  static const Duration directUrlGrace = AudioResolutionRace.defaultDirectGrace;

  /// No track waits longer than this for any source to answer.
  static const Duration raceHardDeadline = AudioResolutionRace.defaultHardDeadline;


  /// Clear cached stream for a song (e.g. after a playback failure)
  static void clearCache(Song song) {
    final cacheKey = '${song.title.trim()}_${song.artist.trim()}'.toLowerCase();
    _cache.remove(cacheKey);
    if (song.id.isNotEmpty) {
      _cache.remove(song.id.toLowerCase());
    }
  }

  static String _cleanText(String text) {
    String cleaned = text
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '') // remove tashkeel
        .replaceAll(
            RegExp(r'\[.*?\]|feat\..*|Official.*|كليب|فيديو كليب|فيديو|أغنية|اغنية',
                caseSensitive: false),
            '');
    cleaned = cleaned.replaceAll(
        RegExp(r'\((?:Official|Audio|Clip|Video|Music|كليب|فيديو|أغنية|اغنية|نسخة|ميكس|ريمكس)[^\)]*\)',
            caseSensitive: false),
        '');
    cleaned = cleaned.replaceAll(RegExp(r'[()\[\]{}]'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r'[^\w\s\u0600-\u06FF]'), ' ');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();

    if (cleaned.isEmpty) {
      cleaned = text.replaceAll(RegExp(r'[^\w\s\u0600-\u06FF]'), ' ').trim();
    }
    return cleaned.isNotEmpty ? cleaned : text.trim();
  }

  /// True for an HLS playlist, which lists segments instead of being audio.
  static bool _isHlsPlaylist(String url) =>
      url.contains('.m3u8') || url.contains('application/vnd.apple.mpegurl');

  /// True when [url] is a network URL that could be the full track: playable,
  /// and not one of the preview hosts the catalogue likes to hand out.
  static bool _isFullAudioUrl(String url) {
    if (!AudioUrlGuard.isPlayable(url)) return false;
    return !url.contains('itunes-assets') &&
        !url.contains('apple.com') &&
        !url.contains('dzcdn.net') &&
        !url.contains('preview');
  }

  /// Resolves the full audio URL and duration for any song.
  ///
  /// [excludedVideoIds] are ids this track has already failed on; a lane that
  /// hands one back is ignored so the race keeps looking.
  static Future<ResolvedAudioInfo> resolveAudio(
    Song song, {
    bool forceFresh = false,
    bool isFallback = false,
    Set<String> excludedVideoIds = const <String>{},
  }) async {
    // 1. Local file – highest priority, zero latency
    if (song.localFilePath != null &&
        song.localFilePath!.isNotEmpty &&
        File(song.localFilePath!).existsSync()) {
      return ResolvedAudioInfo(
          url: song.localFilePath!, duration: song.duration, source: 'local_file');
    }
    if (song.audioUrl.isNotEmpty &&
        (song.audioUrl.startsWith('file://') ||
            (song.audioUrl.startsWith('/') && File(song.audioUrl).existsSync()))) {
      return ResolvedAudioInfo(
          url: song.audioUrl, duration: song.duration, source: 'local_url');
    }

    // 2. Direct full audio URL (if already a full audio stream, e.g. SoundCloud, self-hosted, etc.)
    if (song.audioUrl.isNotEmpty && _isFullAudioUrl(song.audioUrl)) {
      debugPrint('⚡ Instant full direct stream for "${song.title}": ${song.audioUrl}');
      return ResolvedAudioInfo(
        url: song.audioUrl,
        duration: song.duration,
        source: 'direct_full',
      );
    }

    final cacheKey = song.id.isNotEmpty
        ? song.id.toLowerCase()
        : '${song.title.trim()}_${song.artist.trim()}'.toLowerCase();
    final cleanTitle = _cleanText(song.title);
    final cleanArtist = _cleanText(song.artist);

    // 3. Cache hit (skip when forcing fresh resolve)
    if (!forceFresh && !isFallback) {
      final cached = _cache[cacheKey];
      if (cached != null && !cached.isExpired) {
        debugPrint('⚡ Cache hit for "${song.title}"');
        return ResolvedAudioInfo(
          url: cached.url,
          duration: cached.duration ?? song.duration,
          source: cached.source,
          videoId: cached.videoId,
        );
      }
    }

    // 4. Direct YouTube Video ID (songs with yt_ prefix) - instant direct resolution
    if (!forceFresh && !isFallback && song.id.startsWith('yt_')) {
      final videoIdStr = song.id.substring(3);
      try {
        final videoId = VideoId(videoIdStr);
        final result = ResolvedAudioInfo(
          url: '',
          duration: song.duration,
          source: 'youtube_direct',
          videoId: videoId,
        );
        _cache[cacheKey] = _CachedStream(
          url: '',
          duration: song.duration,
          cachedAt: DateTime.now(),
          source: 'youtube_direct',
          videoId: videoId,
        );
        debugPrint('⚡ Direct yt_ ID resolved for full song "${song.title}"');
        return result;
      } catch (e) {
        debugPrint('Invalid yt_ video ID "$videoIdStr": $e');
      }
    }

    // 5. Race every source at once.
    //
    // A lane that returns a playable URL wins outright; a lane that only found
    // a video id holds it and waits [directUrlGrace] for a direct URL to beat
    // it, because the video id still needs the proxy. Losing lanes are ignored:
    // they neither cache nor report.
    final query = cleanArtist.isNotEmpty ? '$cleanTitle $cleanArtist' : cleanTitle;

    // What this device has taught us: how long a video id waits, how much time
    // a source that keeps losing deserves, and which lane to start first.
    await SourceMemory.instance.ensureLoaded();
    final defaults = <String, Duration>{
      'albumaty': albumatyDeadline,
      'soundcloud': soundCloudDeadline,
      'innertube': innerTubeDeadline,
      'youtube_search': youtubeSearchDeadline,
    };
    final plan = SourceMemory.instance.plan(defaultDeadlines: defaults);

    final race = AudioResolutionRace(
      directGrace: plan.directGrace,
      hardDeadline: plan.hardDeadline,
      excludedVideoIds: excludedVideoIds,
    );
    final lanes = <AudioResolutionLane>[
      AudioResolutionLane(
        label: 'albumaty',
        prefersDirect: true,
        deadline: plan.deadlineFor('albumaty', albumatyDeadline),
        run: () async {
          final mp3 = await AlbumatyService.resolveSongMp3(cleanTitle, cleanArtist);
          if (mp3 == null || !AudioUrlGuard.isPlayable(mp3)) return null;
          return ResolvedAudioInfo(
            url: mp3,
            duration: song.duration,
            source: 'albumaty',
          );
        },
      ),
      AudioResolutionLane(
        label: 'soundcloud',
        prefersDirect: true,
        deadline: plan.deadlineFor('soundcloud', soundCloudDeadline),
        run: () => _resolveSoundCloudTrack(cleanTitle, cleanArtist),
      ),
      AudioResolutionLane(
        label: 'innertube',
        prefersDirect: false,
        deadline: plan.deadlineFor('innertube', innerTubeDeadline),
        run: () async {
          final videoIdStr = await _searchYouTubeInnerTube(query);
          if (videoIdStr == null || videoIdStr.isEmpty) return null;
          return ResolvedAudioInfo(
            url: '',
            duration: song.duration,
            source: 'innertube',
            videoId: VideoId(videoIdStr),
          );
        },
      ),
      AudioResolutionLane(
        label: 'youtube_search',
        prefersDirect: false,
        deadline: plan.deadlineFor('youtube_search', youtubeSearchDeadline),
        run: () => _resolveFromYouTube(cleanTitle, cleanArtist, song.duration),
      ),
    ];

    // The lane that won last time goes on the wire first. It only buys a few
    // milliseconds, but it costs nothing and it is the request most likely to
    // be the answer.
    final preferred = plan.preferredLabel;
    if (preferred != null) {
      final index = lanes.indexWhere((lane) => lane.label == preferred);
      if (index > 0) {
        final lane = lanes.removeAt(index);
        lanes.insert(0, lane);
      }
    }

    final stopwatch = Stopwatch()..start();
    final winner = await race.run(lanes);
    stopwatch.stop();

    for (final label in race.timedOut) {
      SourceMemory.instance.recordLoss(label);
    }
    for (final label in race.failed) {
      SourceMemory.instance.recordLoss(label);
    }
    if (winner != null) {
      SourceMemory.instance.recordWin(
        race.winnerLabel ?? winner.source,
        direct: winner.url.isNotEmpty,
        elapsedMs: stopwatch.elapsedMilliseconds,
      );
    }

    if (winner != null) {
      debugPrint('🏁 "${song.title}" resolved by ${race.winnerLabel ?? winner.source} '
          '(${winner.url.isNotEmpty ? AudioUrlGuard.describe(winner.url) : 'video ${winner.videoId?.value}'})'
          '${race.timedOut.isEmpty ? '' : ', gave up on ${race.timedOut.join(', ')}'}');
      _cache[cacheKey] = _CachedStream(
        url: winner.url,
        duration: winner.duration ?? song.duration,
        cachedAt: DateTime.now(),
        source: winner.source,
        videoId: winner.videoId,
      );
      return winner;
    }

    // No audio found
    throw Exception('لم يتم العثور على الأغنية "${song.title}". تحقق من اتصالك بالإنترنت.');
  }

  /// Convenience method that returns only the URL string.
  static Future<String> resolveAudioStream(Song song) async {
    final info = await resolveAudio(song);
    return info.url;
  }

  // ---------------------------------------------------------------------------
  // SoundCloud Full Song Resolver (~400ms for full-length 128kbps MP3 stream)
  // ---------------------------------------------------------------------------
  static String _soundCloudClientId = '3GKD969NJWD1eB6gvQJN0GnueYbcWszv';
  static DateTime? _scClientTime;

  /// The client id lives inside one of several script bundles on the SoundCloud
  /// home page. Fetching them one after another put up to four round trips in
  /// front of the first note, so they go out together and the first bundle that
  /// carries an id wins. The result is kept for twelve hours.
  static Future<String> _getSoundCloudClientId() async {
    if (_scClientTime != null && DateTime.now().difference(_scClientTime!).inHours < 12) {
      return _soundCloudClientId;
    }
    try {
      final res = await http.get(Uri.parse('https://soundcloud.com')).timeout(const Duration(seconds: 2));
      if (res.statusCode == 200) {
        final scripts = RegExp(r'src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)"').allMatches(res.body);
        final urls = scripts.map((m) => m.group(1)!).toList().reversed.take(4).toList();
        final ids = await Future.wait(urls.map(_clientIdFromScript));
        for (final id in ids) {
          if (id != null && id.isNotEmpty) {
            _soundCloudClientId = id;
            _scClientTime = DateTime.now();
            return _soundCloudClientId;
          }
        }
      }
    } catch (_) {}
    return _soundCloudClientId;
  }

  static Future<String?> _clientIdFromScript(String url) async {
    try {
      final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 2));
      final match = RegExp(r'client_id:"([a-zA-Z0-9]{32})"').firstMatch(res.body) ??
          RegExp(r'client_id=([a-zA-Z0-9]{32})').firstMatch(res.body);
      return match?.group(1);
    } catch (_) {
      return null;
    }
  }

  static Future<ResolvedAudioInfo?> _resolveSoundCloudTrack(String title, String artist) async {
    try {
      final clientId = await _getSoundCloudClientId();
      final query = artist.isNotEmpty ? '$title $artist' : title;
      final searchUri = Uri.parse(
          'https://api-v2.soundcloud.com/search/tracks?q=${Uri.encodeComponent(query)}&client_id=$clientId&limit=5');
      final res = await http.get(searchUri).timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final tracks = data['collection'] as List? ?? [];
        for (final track in tracks) {
          final durationMs = track['duration'] as int? ?? 0;
          final duration = Duration(milliseconds: durationMs);
          // Only pick songs that are full length (at least 60 seconds)
          if (duration.inSeconds < 60) continue;

          final media = track['media']?['transcodings'] as List?;
          if (media == null || media.isEmpty) continue;

          // Priority: Progressive MP3 for native seek & full playback
          dynamic selected;
          for (final t in media) {
            final proto = t['format']?['protocol'];
            final mime = t['format']?['mime_type']?.toString() ?? '';
            if (proto == 'progressive' && mime.contains('mpeg')) {
              selected = t;
              break;
            }
          }
          selected ??= media.firstWhere(
            (t) => t['format']?['protocol'] == 'hls',
            orElse: () => null,
          );
          if (selected == null) continue;

          final streamUrlEndpoint = selected['url'] as String?;
          // An empty endpoint here used to become "?client_id=..." and throw
          // "No host specified in URI" from deep inside the HTTP client.
          if (!AudioUrlGuard.isPlayable(streamUrlEndpoint)) continue;

          final streamRes = await http
              .get(Uri.parse('$streamUrlEndpoint?client_id=$clientId'))
              .timeout(const Duration(seconds: 2));
          if (streamRes.statusCode == 200) {
            final streamData = jsonDecode(streamRes.body);
            final streamUrl = streamData['url'] as String?;
            if (AudioUrlGuard.isPlayable(streamUrl)) {
              return ResolvedAudioInfo(
                url: streamUrl!,
                duration: duration,
                source: 'soundcloud_full',
              );
            }
          }
        }
      }
    } catch (_) {
      // Silent on purpose: this lane is one of several running at once, and a
      // lane that loses the race must not report its failure as if it mattered.
    }
    return null;
  }


  // ---------------------------------------------------------------------------
  // YouTube InnerTube API Search (~800ms)
  // ---------------------------------------------------------------------------
  static Future<String?> _searchYouTubeInnerTube(String query) async {
    final ids = await _searchYouTubeInnerTubeCandidates(query, limit: 1);
    return ids.isEmpty ? null : ids.first;
  }

  /// The first few results for [query]. The download path wants more than one:
  /// a search can lead with a video that is unavailable from this device, and
  /// the next result is often the same song.
  static Future<List<String>> _searchYouTubeInnerTubeCandidates(
    String query, {
    int limit = 3,
  }) async {
    final ids = <String>[];
    try {
      final uri = Uri.parse('https://www.youtube.com/youtubei/v1/search');
      final payload = {
        "context": {
          "client": {
            "clientName": "WEB",
            "clientVersion": "2.20231201.00.00",
            "hl": "ar",
            "gl": "EG"
          }
        },
        "query": query
      };

      final res = await http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 3));

      if (res.statusCode == 200) {
        final json = jsonDecode(res.body);
        final sections = json['contents']?['twoColumnSearchResultsRenderer']
            ?['primaryContents']?['sectionListRenderer']?['contents'];
        if (sections != null) {
          for (final sec in sections) {
            final items = sec['itemSectionRenderer']?['contents'];
            if (items != null) {
              for (final item in items) {
                final videoRenderer = item['videoRenderer'];
                if (videoRenderer != null) {
                  final videoId = videoRenderer['videoId'] as String?;
                  if (videoId != null &&
                      videoId.isNotEmpty &&
                      !ids.contains(videoId)) {
                    ids.add(videoId);
                    if (ids.length >= limit) return ids;
                  }
                }
              }
            }
          }
        }
      }
    } catch (_) {
      // Silent: the race reports a lane that failed, once.
    }
    return ids;
  }

  // ---------------------------------------------------------------------------
  // Internal youtube_explode_dart fallback helper
  // ---------------------------------------------------------------------------
  static Future<ResolvedAudioInfo?> _resolveFromYouTube(
    String cleanTitle,
    String cleanArtist,
    Duration targetDuration,
  ) async {
    final queries = <String>[
      if (cleanArtist.isNotEmpty) '$cleanTitle $cleanArtist',
      cleanTitle,
    ];

    for (final query in queries) {
      if (query.trim().isEmpty) continue;
      try {
        final searchResults =
            await yt.search.search(query).timeout(const Duration(seconds: 4));
        if (searchResults.isEmpty) continue;

        Video? selectedVideo;
        for (final video in searchResults.take(5)) {
          final dur = video.duration;
          if (dur != null && dur.inSeconds >= 45 && dur.inMinutes <= 15) {
            selectedVideo = video;
            break;
          }
        }
        selectedVideo ??= searchResults.first;

        return ResolvedAudioInfo(
          url: '',
          duration: selectedVideo.duration ?? targetDuration,
          source: 'youtube',
          videoId: selectedVideo.id,
        );
      } catch (_) {
        // Silent: the race reports a lane that failed, once.
      }
    }
    return null;
  }

  /// Picks the best audio-only stream: prefers MP4/AAC for ExoPlayer compatibility,
  /// falls back to highest-bitrate regardless of container.
  static AudioOnlyStreamInfo _pickBestAudioStream(
      List<AudioOnlyStreamInfo> streams) {
    final mp4Streams =
        streams.where((s) => s.container.name.toLowerCase() == 'mp4').toList();
    return mp4Streams.isNotEmpty
        ? mp4Streams.withHighestBitrate()
        : streams.withHighestBitrate();
  }

  // ---------------------------------------------------------------------------
  // Download helpers (used by DownloadService / FavoritesRepository)
  // ---------------------------------------------------------------------------

  /// Downloads full song audio to a local target file.
  /// Works with both YouTube audio streams and direct HTTP audio URLs.
  /// Downloads full song audio to a local target file.
  ///
  /// A playable stream is not the same thing as a downloadable file: an HLS
  /// playlist plays fine and saves as a few kilobytes of text. So the order
  /// here is "a real file first" - a direct MP3 from the resolver, then a
  /// YouTube audio stream - and the playlist is only ever a playback source.
  static Future<Duration> downloadAudioStreamToFile(
    Song song,
    File targetFile, {
    void Function(double progress)? onProgress,
    ResolvedAudioInfo? resolved,
  }) async {
    final info = resolved ?? await resolveAudio(song);
    final duration = info.duration ?? song.duration;

    // 0. Playback may already have fetched this exact audio into the proxy
    //    cache. Those bytes are the track, so copying them costs nothing and
    //    saves the second full transfer this used to make.
    final cacheVideoId = info.videoId?.value ??
        (song.id.startsWith('yt_') && song.id.length > 3
            ? song.id.substring(3)
            : null);
    if (cacheVideoId != null && cacheVideoId.isNotEmpty) {
      final promoted = await AudioStreamingProxy.promoteCachedAudio(
        cacheVideoId,
        targetFile,
        duration,
      );
      if (promoted != null) {
        debugPrint('♻️ Saved "${song.title}" from the bytes playback already fetched');
        return promoted;
      }
    }
    final cleanTitle = _cleanText(song.title);
    final cleanArtist = _cleanText(song.artist);
    final query = cleanArtist.isNotEmpty ? '$cleanTitle $cleanArtist' : cleanTitle;

    // 1. A URL that is an actual audio file.
    var directUrl = info.url;
    if (_isHlsPlaylist(directUrl)) {
      // SoundCloud handed back a playlist. Albumaty serves direct MP3s, so ask
      // it for a real file before giving up on the direct route.
      final mp3 = await AlbumatyService.resolveSongMp3(cleanTitle, cleanArtist)
          .timeout(albumatyDeadline, onTimeout: () => null);
      directUrl = AudioUrlGuard.isPlayable(mp3) ? mp3! : '';
    }
    if (directUrl.isNotEmpty &&
        AudioUrlGuard.isPlayable(directUrl) &&
        !_isHlsPlaylist(directUrl) &&
        !directUrl.contains('googlevideo.com')) {
      if (await _downloadDirectUrl(directUrl, targetFile, duration, onProgress)) {
        debugPrint('✅ Downloaded "${song.title}" via direct HTTP stream');
        return duration;
      }
    }

    // 2. YouTube audio, starting with the id the resolver already found.
    final candidates = <VideoId>[];
    void addCandidate(VideoId? id) {
      if (id == null || id.value.isEmpty) return;
      if (candidates.any((existing) => existing.value == id.value)) return;
      candidates.add(id);
    }

    addCandidate(info.videoId);
    if (song.id.startsWith('yt_')) {
      try {
        addCandidate(VideoId(song.id.substring(3)));
      } catch (_) {}
    }
    if (candidates.isEmpty) {
      // A fresh search is the last way to get a file for a track whose only
      // playable source was a playlist.
      for (final id in await _searchYouTubeInnerTubeCandidates(query, limit: 3)) {
        try {
          addCandidate(VideoId(id));
        } catch (_) {}
      }
    }

    for (final videoId in candidates) {
      if (await _downloadYouTubeAudio(videoId, targetFile, duration, onProgress)) {
        return duration;
      }
    }

    throw Exception('تعذر تحميل الأغنية "${song.title}". يرجى التحقق من اتصال الإنترنت.');
  }

  /// One YouTube audio download. Returns true when a usable file was written.
  static Future<bool> _downloadYouTubeAudio(
    VideoId videoId,
    File targetFile,
    Duration duration,
    void Function(double progress)? onProgress,
  ) async {
    try {
      final manifest = await yt.videos.streamsClient
          .getManifest(videoId, requireWatchPage: false)
          .timeout(const Duration(seconds: 10));
      final audioOnlyStreams = manifest.audioOnly;
      if (audioOnlyStreams.isEmpty) return false;

      final bestStream = _pickBestAudioStream(audioOnlyStreams);
      final stream = yt.videos.streamsClient.get(bestStream);
      final sink = targetFile.openWrite();
      var received = 0;
      final total = bestStream.size.totalBytes;

      await for (final chunk in stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && onProgress != null) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
      await sink.close();

      final written = targetFile.existsSync() ? targetFile.lengthSync() : 0;
      if (AudioFileValidator.isUsable(bytes: written, duration: duration)) {
        debugPrint('✅ Downloaded via YouTube streamsClient (${videoId.value}, $written bytes)');
        return true;
      }
      debugPrint('⚠️ Rejected YouTube download for ${videoId.value}: '
          '${AudioFileValidator.rejectionReason(bytes: written, duration: duration)}');
      if (targetFile.existsSync()) {
        try { targetFile.deleteSync(); } catch (_) {}
      }
      return false;
    } catch (e) {
      debugPrint('YouTube streamsClient download error for ${videoId.value}: $e');
      if (targetFile.existsSync()) {
        try { targetFile.deleteSync(); } catch (_) {}
      }
      return false;
    }
  }

  /// One direct HTTP download. Returns true when a usable file was written.
  static Future<bool> _downloadDirectUrl(
    String url,
    File targetFile,
    Duration duration,
    void Function(double progress)? onProgress,
  ) async {
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url));
      final response = await client.send(request).timeout(const Duration(seconds: 25));
      if (response.statusCode < 200 || response.statusCode >= 300) return false;

      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = targetFile.openWrite();

      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && onProgress != null) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
      await sink.flush();
      await sink.close();

      final written = targetFile.existsSync() ? targetFile.lengthSync() : 0;
      if (AudioFileValidator.isUsable(bytes: written, duration: duration)) {
        return true;
      }
      // A few kilobytes is a preview, an error page or a truncated segment.
      // Saying so here is what stops it becoming a mystery in the store.
      debugPrint('⚠️ Rejected direct download from ${AudioUrlGuard.describe(url)}: '
          '${AudioFileValidator.rejectionReason(bytes: written, duration: duration)}');
      if (targetFile.existsSync()) {
        try { targetFile.deleteSync(); } catch (_) {}
      }
      return false;
    } catch (e) {
      debugPrint('Direct HTTP download error from ${AudioUrlGuard.describe(url)}: $e');
      if (targetFile.existsSync()) {
        try { targetFile.deleteSync(); } catch (_) {}
      }
      return false;
    } finally {
      client.close();
    }
  }
}
