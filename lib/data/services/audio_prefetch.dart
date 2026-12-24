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
/// The win being bought here is the resolution: which source answers for this
/// track, and the URL it gave back. That is the half second or more the race
/// costs, and it is free to keep in memory.
///
/// What it deliberately does not do is pull the next track's audio. The two
/// branches are bounded differently, and neither transfers a song:
///
///  * a video id: the stream manifest is resolved and the URL is held. No audio
///    bytes are requested at all, and the proxy's byte cache - which downloads a
///    whole track - is not touched.
///  * a direct URL: one ranged request of at most [warmBytes], which for an HLS
///    playlist (what SoundCloud returns) is a few hundred bytes. It buys a warm
///    DNS, TLS and CDN edge; the bytes are thrown away on purpose.
///
/// The full track is still fetched, by the offline save, once he has actually
/// listened to it.
class AudioPrefetch {
  AudioPrefetch._();

  /// The most prefetching will ever request from a direct URL. An HLS playlist
  /// answers in a few hundred bytes, so in practice this is a ceiling.
  static const int warmBytes = 48 * 1024;

  /// How a video id is warmed. Manifest only; see [AudioStreamingProxy.warmManifest].
  static Future<bool> Function(String videoId) manifestWarmer =
      AudioStreamingProxy.warmManifest;

  /// How a direct URL is warmed. Returns the bytes read.
  static Future<int> Function(String url) urlWarmer = _warmUrl;

  /// Puts the two warmers back to the real ones.
  @visibleForTesting
  static void resetWarmers() {
    manifestWarmer = AudioStreamingProxy.warmManifest;
    urlWarmer = _warmUrl;
  }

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
      await urlWarmer(choice.directUrl!);
      return;
    }

    // Manifest only. Nothing here asks for the audio body, and nothing here
    // fills the byte cache.
    try {
      await manifestWarmer(choice.videoId!);
    } catch (e) {
      debugPrint('Prefetch could not warm video ${choice.videoId}: $e');
    }
  }

  /// A bounded read of the first bytes, thrown away on purpose.
  static Future<int> _warmUrl(String url) async {
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers['Range'] = 'bytes=0-${warmBytes - 1}';
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 6));
      if (response.statusCode >= 400) return 0;
      var read = 0;
      await for (final chunk in response.stream) {
        read += chunk.length;
        if (read >= warmBytes) break;
      }
      return read;
    } catch (_) {
      // A prefetch that fails costs nothing; the real request will try again.
      return 0;
    }
  }
}
