import 'package:flutter/foundation.dart';

import 'audio_url_guard.dart';
import 'resolved_audio_info.dart';

/// What the player should actually open for a track.
class PlaybackSourceChoice {
  const PlaybackSourceChoice.direct(this.directUrl)
      : videoId = null,
        isDirect = true;

  const PlaybackSourceChoice.proxied(this.videoId)
      : directUrl = null,
        isDirect = false;

  /// A URL the player can open without help.
  final String? directUrl;

  /// A YouTube id that still needs the local proxy to become a stream.
  final String? videoId;

  final bool isDirect;
}

/// Decides between a direct stream and the local proxy.
///
/// The rule is the one his log argues for: if a source handed back a URL that
/// can be played as-is, play it, whatever its label says. The previous version
/// kept a hard-coded list of "direct" source names, so an Albumaty MP3 found by
/// the fallback search was not on the list and the track went through the proxy
/// instead - the slowest path - while the working MP3 sat unused.
class PlaybackSourcePolicy {
  PlaybackSourcePolicy._();

  static PlaybackSourceChoice choose(
    ResolvedAudioInfo info, {
    String songId = '',
    Set<String> excludedVideoIds = const <String>{},
  }) {
    if (AudioUrlGuard.isPlayable(info.url)) {
      return PlaybackSourceChoice.direct(info.url.trim());
    }

    final id = info.videoId?.value ??
        (songId.startsWith('yt_') && songId.length > 3 ? songId.substring(3) : null);
    if (id != null && id.isNotEmpty && !excludedVideoIds.contains(id)) {
      return PlaybackSourceChoice.proxied(id);
    }

    debugPrint('No playable source for "$songId": '
        'url ${AudioUrlGuard.describe(info.url)} from ${info.source}, '
        'video id ${id ?? '-'}'
        '${id != null && excludedVideoIds.contains(id) ? ' (already failed)' : ''}');
    throw StateError(
      'no playable source for $songId: '
      '${info.source} returned ${AudioUrlGuard.describe(info.url)} '
      'and no usable video id',
    );
  }
}
