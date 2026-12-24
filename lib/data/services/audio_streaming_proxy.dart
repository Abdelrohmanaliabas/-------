import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../../domain/models/song.dart';
import 'audio_url_guard.dart';
import 'download_service.dart';
import 'song_audio_resolver.dart';

/// Local HTTP proxy that serves YouTube audio streams and local cached songs with transparent byte-range streaming.
/// ExoPlayer connects to:
/// - http://127.0.0.1:PORT/stream?v=VIDEO_ID
/// - http://127.0.0.1:PORT/play?id=SONG_ID
class AudioStreamingProxy {
  AudioStreamingProxy._();

  static HttpServer? _server;
  static int _port = 0;
  static YoutubeExplode? _yt;
  static YoutubeExplode get _ytClient => _yt ??= YoutubeExplode();
  static final http.Client _httpClient = http.Client();

  // Registry of current active queue songs: songId → Song
  static final Map<String, Song> _songsRegistry = {};

  // Pre-loaded stream info cache: videoId → best AudioOnlyStreamInfo
  static final Map<String, AudioOnlyStreamInfo> _streamInfoCache = {};

  // Active caching tasks: videoId → Future<File?>
  static final Map<String, Future<File?>> _activeCachingTasks = {};

  // Manifests being fetched: videoId → Future<AudioOnlyStreamInfo?>. Two callers
  // asking for the same video share one fetch instead of paying for two.
  static final Map<String, Future<AudioOnlyStreamInfo?>> _manifestFetches = {};

  /// A manifest is a small JSON document that normally arrives in well under a
  /// second. Fifteen seconds was long enough to hide a dead video and stall the
  /// player twice over in his log; four seconds is several round trips' worth.
  static const Duration manifestDeadline = Duration(milliseconds: 4000);

  static Directory? _cacheDir;

  /// Tests point this at a temp directory; the app uses the real cache.
  @visibleForTesting
  static Future<Directory> Function()? debugCacheDirectory;

  /// A cache file smaller than this is not a track.
  static const int minimumCacheBytes = 50000;

  /// Completes when the transfer playback is making for a video has produced a
  /// full cache file. This is what lets the offline save reuse those bytes
  /// instead of fetching the same audio a second time.
  static final Map<String, Completer<File?>> _playbackCacheDone = {};

  static Future<Directory> _getCacheDirectory() async {
    if (debugCacheDirectory != null) return debugCacheDirectory!();
    if (_cacheDir != null) return _cacheDir!;
    final temp = await getTemporaryDirectory();
    final dir = Directory('${temp.path}/mazikty_stream_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheDir = dir;
    return dir;
  }

  // -------------------------------------------------------------------------
  // Public API
  // -------------------------------------------------------------------------

  /// Starts the proxy if not already running. Returns the port number.
  static Future<int> ensureStarted() async {
    if (_server != null && _port > 0) return _port;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _port = _server!.port;
    _server!.listen(_handleRequest, onError: (e) {
      debugPrint('AudioProxy server error: $e');
    });
    debugPrint('🎵 AudioStreamingProxy started on port $_port');
    return _port;
  }

  /// Register a list of songs into the active proxy registry.
  static void registerSongs(Iterable<Song> songs) {
    for (final song in songs) {
      _songsRegistry[song.id] = song;
    }
  }

  /// Returns the proxy URL for a given YouTube video ID with native .m4a audio container hint.
  static String getStreamUrl(String videoId) {
    assert(_port > 0, 'AudioStreamingProxy.ensureStarted() must be called first');
    return 'http://127.0.0.1:$_port/stream.m4a?v=$videoId';
  }

  /// Returns the direct CDN stream URL for a given YouTube video ID if available.
  static String? getDirectStreamUrl(String videoId) {
    return _streamInfoCache[videoId]?.url.toString();
  }

  /// Returns the proxy URL for a given Song.
  static String getSongStreamUrl(Song song) {
    assert(_port > 0, 'AudioStreamingProxy.ensureStarted() must be called first');
    _songsRegistry[song.id] = song;
    return 'http://127.0.0.1:$_port/play?id=${Uri.encodeComponent(song.id)}';
  }

  /// True when a stream URL is actually usable. A player response for an
  /// unavailable video yields an empty url, and handing that to Uri.parse deep
  /// inside the proxy is how "No host specified in URI" used to appear.
  static bool _isUsableStreamUrl(String url) => AudioUrlGuard.isPlayable(url);

  /// One manifest fetch per video, shared by everyone who wants it.
  static Future<AudioOnlyStreamInfo?> _manifestFor(String videoId) {
    final cached = _streamInfoCache[videoId];
    if (cached != null) {
      if (_isUsableStreamUrl(cached.url.toString())) return Future.value(cached);
      // A cached entry whose URL is empty would throw from inside the HTTP
      // client the moment it is used. Drop it and look again.
      _streamInfoCache.remove(videoId);
    }
    final inFlight = _manifestFetches[videoId];
    if (inFlight != null) return inFlight;
    final fetch = _fetchManifest(videoId);
    _manifestFetches[videoId] = fetch;
    return fetch.whenComplete(() => _manifestFetches.remove(videoId));
  }

  static Future<AudioOnlyStreamInfo?> _fetchManifest(String videoId) async {
    try {
      final manifest = await _ytClient.videos.streamsClient
          .getManifest(videoId, requireWatchPage: false)
          .timeout(manifestDeadline);

      final audioStreams = manifest.audioOnly;
      if (audioStreams.isEmpty) {
        debugPrint('⚠️ No audio streams found for $videoId');
        return null;
      }

      final mp4Streams = audioStreams
          .where((s) => s.container.name.toLowerCase() == 'mp4')
          .toList();
      final chosen = mp4Streams.isNotEmpty
          ? mp4Streams.withHighestBitrate()
          : audioStreams.withHighestBitrate();
      if (!_isUsableStreamUrl(chosen.url.toString())) {
        debugPrint('Stream for $videoId has no usable URL (video unavailable or age-gated)');
        return null;
      }
      _streamInfoCache[videoId] = chosen;
      return chosen;
    } on TimeoutException {
      debugPrint('⏱ Manifest for $videoId did not arrive within '
          '${manifestDeadline.inMilliseconds}ms');
      return null;
    } catch (e) {
      debugPrint('❌ Manifest fetch failed for $videoId: $e');
      return null;
    }
  }

  /// Resolves the stream manifest for a video and holds the URL, without
  /// requesting a single byte of audio.
  ///
  /// This is what a prefetch is allowed to do. The manifest is the thing that
  /// costs a round trip when playback starts; the body is the track itself, and
  /// pulling that ahead of a play is spending his data on a song he may never
  /// reach.
  static Future<bool> warmManifest(String videoId) async {
    final stream = await _manifestFor(videoId);
    if (stream == null) return false;
    debugPrint('🔥 Manifest warmed for $videoId (no audio bytes requested)');
    return true;
  }

  /// The complete byte cache for a video, if playback has already fetched it.
  static Future<File?> completedCacheFile(String videoId) async {
    final dir = await _getCacheDirectory();
    final file = File('${dir.path}/$videoId.m4a');
    if (!await file.exists()) return null;
    if (await file.length() <= minimumCacheBytes) return null;
    return file;
  }

  /// Waits for the transfer playback already started, so its bytes can be saved
  /// instead of downloaded again. Returns the file when it is complete.
  static Future<File?> waitForCompletedCache(
    String videoId, {
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final existing = await completedCacheFile(videoId);
    if (existing != null) return existing;

    final pending = _playbackCacheDone[videoId];
    if (pending != null) {
      try {
        final file = await pending.future.timeout(timeout);
        if (file != null && await file.exists()) return file;
      } on TimeoutException {
        debugPrint('⏳ Playback cache for $videoId did not finish in '
            '${timeout.inMinutes}m; the save will fetch it itself');
      }
    }
    return completedCacheFile(videoId);
  }

  /// Copies the cache playback already produced into [target].
  ///
  /// This is what keeps a played YouTube-sourced track to a single transfer:
  /// the bytes were fetched to play it, and the same bytes become the offline
  /// copy. Returns the duration when the copy worked, null when there was no
  /// complete cache to copy.
  static Future<Duration?> promoteCachedAudio(
    String videoId,
    File target,
    Duration duration,
  ) async {
    final cached = await completedCacheFile(videoId);
    if (cached == null) return null;
    try {
      if (target.existsSync()) target.deleteSync();
      await cached.copy(target.path);
      final written = target.existsSync() ? target.lengthSync() : 0;
      if (written <= minimumCacheBytes) {
        if (target.existsSync()) target.deleteSync();
        return null;
      }
      debugPrint('♻️ Reused the playback cache for $videoId ($written bytes)');
      return duration;
    } catch (e) {
      debugPrint('Could not reuse the playback cache for $videoId: $e');
      return null;
    }
  }

  /// Pre-fetches the best audio stream info for a video **and** starts the
  /// background byte cache, which downloads the whole track.
  ///
  /// Playback no longer calls this: the offline save is the one path allowed to
  /// fetch a whole track, and running both downloaded the same audio twice. Use
  /// [warmManifest] when all you want is a head start.
  static Future<bool> preloadStream(String videoId) async {
    try {
      final cacheDir = await _getCacheDirectory();
      final cacheFile = File('${cacheDir.path}/$videoId.m4a');
      if (await cacheFile.exists() && await cacheFile.length() > 50000) {
        return true;
      }

      final bestStream = await _manifestFor(videoId);
      if (bestStream == null) return false;

      // Start pre-caching audio bytes immediately in background
      unawaited(_ensureCached(videoId, bestStream));
      debugPrint('✅ Pre-loaded & caching stream for $videoId (${bestStream.container.name})');
      return true;
    } catch (e) {
      debugPrint('❌ AudioProxy preload error for v=$videoId: $e');
      return false;
    }
  }

  /// Pre-loads audio for a song in background.
  static Future<void> preloadSong(Song song) async {
    _songsRegistry[song.id] = song;
    try {
      final offline = await DownloadService.findOfflinePathForSong(song);
      if (offline != null && File(offline).existsSync()) {
        return;
      }
      final resolved = await SongAudioResolver.resolveAudio(song);
      final vId = resolved.videoId?.value ?? (song.id.startsWith('yt_') ? song.id.substring(3) : null);
      if (vId != null && vId.isNotEmpty) {
        await preloadStream(vId);
      }
    } catch (_) {}
  }

  /// Evicts the cached stream info for a video.
  static void evictCache(String videoId) {
    _streamInfoCache.remove(videoId);
  }

  // -------------------------------------------------------------------------
  // Internal request handler
  // -------------------------------------------------------------------------

  static Future<void> _handleRequest(HttpRequest req) async {
    try {
      if (req.uri.path == '/play') {
        final songId = req.uri.queryParameters['id'];
        if (songId == null || songId.isEmpty) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }

        final song = _songsRegistry[songId] ??
            Song(
              id: songId,
              title: 'Unknown',
              artist: 'Unknown',
              album: '',
              artworkUrl: '',
              audioUrl: '',
              genre: 'عام',
              duration: Duration.zero,
            );

        // 1. Check local offline file
        final offlinePath = await DownloadService.findOfflinePathForSong(song);
        if (offlinePath != null) {
          final file = File(offlinePath);
          if (await file.exists() && await file.length() > 10240) {
            await _serveLocalFile(req, file);
            return;
          }
        }

        // 2. Resolve audio
        final resolved = await SongAudioResolver.resolveAudio(song);
        final vId = resolved.videoId?.value ??
            (song.id.startsWith('yt_') ? song.id.substring(3) : null);

        if (vId != null && vId.isNotEmpty) {
          await _serveYouTubeStream(req, vId);
          return;
        }

        if (_isUsableStreamUrl(resolved.url)) {
          await _pipeRemoteUrl(req, resolved.url);
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      // Stream route: /stream or /stream.m4a or /stream.mp3
      if (req.uri.path == '/stream' || req.uri.path == '/stream.m4a' || req.uri.path == '/stream.mp3') {
        final videoId = req.uri.queryParameters['v'];
        if (videoId != null && videoId.isNotEmpty) {
          await _serveYouTubeStream(req, videoId);
          return;
        }
      }

      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
    } catch (e) {
      debugPrint('AudioProxy request error: $e');
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      } catch (_) {}
    }
  }

  static Future<void> _serveLocalFile(HttpRequest req, File file) async {
    final length = await file.length();
    final rangeHeader = req.headers.value('range');

    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final parts = rangeHeader.substring(6).split('-');
      final start = int.tryParse(parts[0]) ?? 0;
      final end = (parts.length > 1 && parts[1].isNotEmpty)
          ? int.tryParse(parts[1]) ?? (length - 1)
          : (length - 1);
      final clampedEnd = end.clamp(start, length - 1);
      final contentLength = clampedEnd - start + 1;

      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$clampedEnd/$length');
      req.response.headers.set(HttpHeaders.contentLengthHeader, contentLength.toString());
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');

      if (req.method != 'HEAD') {
        await req.response.addStream(file.openRead(start, clampedEnd + 1));
      }
    } else {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentLengthHeader, length.toString());
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');
      if (req.method != 'HEAD') {
        await req.response.addStream(file.openRead());
      }
    }
    await req.response.close();
  }

  /// How many times the background byte cache has been started. Tests use it to
  /// prove that a prefetch never transfers a track.
  @visibleForTesting
  static int byteCacheStarts = 0;

  static Future<File?> _ensureCached(String videoId, AudioOnlyStreamInfo bestStream) {
    if (_activeCachingTasks.containsKey(videoId)) {
      return _activeCachingTasks[videoId]!;
    }
    byteCacheStarts++;

    final completer = Completer<File?>();
    _activeCachingTasks[videoId] = completer.future;

    () async {
      final cacheDir = await _getCacheDirectory();
      final cacheFile = File('${cacheDir.path}/$videoId.m4a');
      if (await cacheFile.exists() && await cacheFile.length() > 50000) {
        completer.complete(cacheFile);
        _activeCachingTasks.remove(videoId);
        return;
      }

      final tmpFile = File('${cacheDir.path}/$videoId.tmp');
      if (!_isUsableStreamUrl(bestStream.url.toString())) {
        debugPrint('Refusing to cache $videoId: the stream URL has no host');
        completer.complete(null);
        _activeCachingTasks.remove(videoId);
        return;
      }
      try {
        final stream = _ytClient.videos.streamsClient.get(bestStream);
        final sink = tmpFile.openWrite();
        var written = 0;
        await for (final chunk in stream) {
          sink.add(chunk);
          written += chunk.length;
        }
        await sink.flush();
        await sink.close();

        if (written > 50000 && await tmpFile.exists()) {
          if (await cacheFile.exists()) await cacheFile.delete();
          await tmpFile.rename(cacheFile.path);
          debugPrint('⚡ Background cached full stream for $videoId ($written bytes)');
          completer.complete(cacheFile);
        } else {
          completer.complete(null);
        }
      } catch (e) {
        debugPrint('Background caching error for $videoId: $e');
        if (await tmpFile.exists()) {
          try { await tmpFile.delete(); } catch (_) {}
        }
        completer.complete(null);
      } finally {
        _activeCachingTasks.remove(videoId);
      }
    }();

    return completer.future;
  }

  static Future<void> _streamAndCache(
    HttpRequest req,
    AudioOnlyStreamInfo bestStream,
    File cacheFile,
    String videoId,
  ) async {
    final totalBytes = bestStream.size.totalBytes;
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');
    if (totalBytes > 0) {
      req.response.headers.set(HttpHeaders.contentLengthHeader, totalBytes.toString());
    }

    Completer<File?>? done;
    if (!_playbackCacheDone.containsKey(videoId) && !await cacheFile.exists()) {
      done = Completer<File?>();
      _playbackCacheDone[videoId] = done;
    }

    final tmpFile = File('${cacheFile.path}.tmp');
    IOSink? sink;
    try {
      sink = tmpFile.openWrite();
    } catch (_) {}

    final stream = _ytClient.videos.streamsClient.get(bestStream);
    var bytesWritten = 0;
    bool clientConnected = true;

    try {
      await for (final chunk in stream) {
        if (sink != null) {
          sink.add(chunk);
          bytesWritten += chunk.length;
        }
        if (clientConnected) {
          try {
            req.response.add(chunk);
          } catch (_) {
            clientConnected = false;
          }
        }
      }
      if (sink != null) {
        await sink.flush();
        await sink.close();
        sink = null;
        if (bytesWritten > minimumCacheBytes && await tmpFile.exists()) {
          if (await cacheFile.exists()) await cacheFile.delete();
          await tmpFile.rename(cacheFile.path);
          debugPrint('⚡ Stream fully cached for $videoId ($bytesWritten bytes)');
          if (done != null && !done.isCompleted) done.complete(cacheFile);
        }
      }
    } catch (e) {
      debugPrint('Streaming error for $videoId: $e');
    } finally {
      if (sink != null) {
        try { await sink.close(); } catch (_) {}
      }
      if (await tmpFile.exists() && !await cacheFile.exists()) {
        try { await tmpFile.delete(); } catch (_) {}
      }
      if (done != null && !done.isCompleted) done.complete(null);
      if (identical(_playbackCacheDone[videoId], done)) {
        _playbackCacheDone.remove(videoId);
      }
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  static Future<void> _serveYouTubeStream(HttpRequest req, String videoId) async {
    final rangeHeader = req.headers.value('range');
    final isHead = req.method == 'HEAD';

    // 1. Check if stream is already cached on local disk
    final cacheDir = await _getCacheDirectory();
    final cacheFile = File('${cacheDir.path}/$videoId.m4a');
    if (await cacheFile.exists() && await cacheFile.length() > 50000) {
      await _serveLocalFile(req, cacheFile);
      return;
    }

    // 2. Resolve best stream (shared with any preload already in flight)
    final bestStream = await _manifestFor(videoId);
    if (bestStream == null) {
      debugPrint('Stream for $videoId has no usable URL; refusing to serve it');
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }

    if (isHead) {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');
      req.response.headers.set(HttpHeaders.contentLengthHeader, bestStream.size.totalBytes.toString());
      await req.response.close();
      return;
    }

    // 3. Parse requested byte range
    int start = 0;
    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final spec = rangeHeader.substring(6).trim();
      final parts = spec.split('-');
      if (parts[0].isNotEmpty) {
        start = int.tryParse(parts[0]) ?? 0;
      }
    }

    // Initial playback from byte 0: stream in real-time while writing to cache
    if (start == 0) {
      await _streamAndCache(req, bestStream, cacheFile, videoId);
      return;
    }

    // Seeking (start > 0): Wait for background caching to finish (typically 1-2s)
    // so seeking can be served locally with 100% reliability and zero 403 errors!
    debugPrint('⏳ Seeking to byte $start for $videoId, awaiting stream cache…');
    File? cached = await (_activeCachingTasks[videoId] ?? _ensureCached(videoId, bestStream))
        .timeout(const Duration(seconds: 5), onTimeout: () => null);

    if (cached != null && await cached.exists() && await cached.length() > 50000) {
      await _serveLocalFile(req, cached);
      return;
    }

    // Fallback: If caching timed out, pipe direct remote stream
    await _pipeRemoteUrl(req, bestStream.url.toString(), totalBytes: bestStream.size.totalBytes, videoId: videoId);
  }

  static Future<void> _pipeRemoteUrl(
    HttpRequest req,
    String targetUrl, {
    int? totalBytes,
    String? videoId,
  }) async {
    if (!_isUsableStreamUrl(targetUrl)) {
      debugPrint('Refusing to proxy an empty or hostless URL for ${videoId ?? 'unknown video'}');
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }
    final rangeHeader = req.headers.value('range');
    final isHead = req.method == 'HEAD';

    if (isHead) {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');
      if (totalBytes != null && totalBytes > 0) {
        req.response.headers.set(HttpHeaders.contentLengthHeader, totalBytes.toString());
      }
      await req.response.close();
      return;
    }

    final upstreamReq = http.Request('GET', Uri.parse(targetUrl));
    if (rangeHeader != null && rangeHeader.isNotEmpty) {
      upstreamReq.headers['Range'] = rangeHeader;
    }
    upstreamReq.headers['User-Agent'] =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

    try {
      final streamedRes = await _httpClient.send(upstreamReq);
      req.response.statusCode = streamedRes.statusCode;
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');

      streamedRes.headers.forEach((name, value) {
        final lower = name.toLowerCase();
        if (lower == 'content-length' || lower == 'content-range') {
          req.response.headers.set(name, value);
        }
      });

      await req.response.addStream(streamedRes.stream);
    } catch (e) {
      debugPrint('Proxy pipe error: $e');
    } finally {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  static void dispose() {
    _server?.close(force: true);
    _server = null;
    _port = 0;
    _yt?.close();
    _yt = null;
    _streamInfoCache.clear();
    _songsRegistry.clear();
    _activeCachingTasks.clear();
    _manifestFetches.clear();
    _playbackCacheDone.clear();
  }
}
