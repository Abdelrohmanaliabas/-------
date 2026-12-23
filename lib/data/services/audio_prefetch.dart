import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../domain/models/song.dart';
import 'audio_streaming_proxy.dart';
import 'playback_source_policy.dart';
import 'song_audio_resolver.dart';

/// Warms the track that comes next, so pressing Next is not the moment the app
/// starts looking for audio.
///
/// Two things are warmed, and they are deliberately different:
///
///  * the resolution itself - which source wins for this track, and the URL it
///    gave back. That is the half second or more the race costs, and it is free
///    to keep in memory.
///  * the first bytes of that URL. For a YouTube id this is the proxy's manifest
///    plus its byte cache, which the offline save fills anyway. For a direct URL
///    it is a short ranged request, [warmBytes] at most, which warms DNS, TLS
///    and the CDN edge.
///
/// What it does not do is download the next track. The player fetches its own
/// segments; pulling more than a first slice ahead would spend his data on
/// tracks he may never reach.
class AudioPrefetch {
  AudioPrefetch._();

  /// The most prefetching will pull from a direct URL. An HLS playlist answers
  /// in a few hundred bytes, so in practice this is the ceiling, not the cost.
  static const int warmBytes = 48 * 1024;

  static final http.Client _client = http.Client();

  /// Resolves [song] and warms what playing it will need. Returns the result so
  /// the caller can reuse it; null when nothing could be resolved.
  static Future<ResolvedAudioInfo?> warm(Song song) async {
    try {
      final info = await SongAudioResolver.resolveAudio(song);
      await warmResolved(info, songId: song.id);
      return info;
    } catch (e) {
      debugPrint('Prefetch for "${song.title}" found nothing: $e');
      return null;
    }
  }

  /// Warms an already resolved track.
  static Future<void> warmResolved(
    ResolvedAudioInfo info, {
    required String songId,
  }) async {
    final PlaybackSourceChoice choice;
    try {
      choice = PlaybackSourcePolicy.choose(info, songId: songId);
    } on StateError {
      return;
    }

    if (choice.isDirect) {
      await _warmUrl(choice.directUrl!);
      return;
    }

    try {
      await AudioStreamingProxy.ensureStarted();
      await AudioStreamingProxy.preloadStream(choice.videoId!);
    } catch (e) {
      debugPrint('Prefetch could not warm video ${choice.videoId}: $e');
    }
  }

  /// A bounded read of the first bytes, thrown away on purpose: what it buys is
  /// a warm connection and a warm edge, not a saved copy.
  static Future<void> _warmUrl(String url) async {
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers['Range'] = 'bytes=0-${warmBytes - 1}';
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 6));
      if (response.statusCode >= 400) return;
      var read = 0;
      await for (final chunk in response.stream) {
        read += chunk.length;
        if (read >= warmBytes) break;
      }
    } catch (_) {
      // A prefetch that fails costs nothing; the real request will try again.
    }
  }
}
