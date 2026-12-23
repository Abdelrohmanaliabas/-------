import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// Information regarding the resolved audio stream.
///
/// A result is one of two things, and the player treats them very differently:
///  * a direct, playable URL that can go straight to the player, or
///  * a video id that has to be turned into a stream by the local proxy.
///
/// Keeping both in one type is what let a direct MP3 sit unused while the proxy
/// ground through manifest timeouts for a video id in the same result.
class ResolvedAudioInfo {
  final String url;
  final Duration? duration;
  final String source;
  final VideoId? videoId;

  const ResolvedAudioInfo({
    required this.url,
    this.duration,
    required this.source,
    this.videoId,
  });

  bool get hasVideoId => videoId != null && videoId!.value.isNotEmpty;

  @override
  String toString() => 'ResolvedAudioInfo(source: $source, url: $url, '
      'videoId: ${videoId?.value ?? '-'})';
}
