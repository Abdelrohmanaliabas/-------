/// Decides whether a downloaded file is plausibly audio.
///
/// The app had two different answers to that question - ten kilobytes in the
/// resolver, sixteen in the offline store - and neither looked at the track it
/// was downloading. A 13 KB file for a four-minute song passed one check and
/// failed the other, which is how a broken download became an unexplained
/// storage error.
///
/// The rule here is the one that actually describes the situation: audio needs
/// roughly a kilobyte for every quarter second at any usable bitrate, so a file
/// far smaller than its own duration cannot be the song. Files with an unknown
/// duration fall back to a plain floor.
class AudioFileValidator {
  AudioFileValidator._();

  /// No real track is smaller than this, whatever its duration claims.
  static const int absoluteFloorBytes = 32 * 1024;

  /// Bytes per second of audio below which a file cannot be the track: 32 kbps.
  static const int minimumBytesPerSecond = 4000;

  /// Durations shorter than this are treated as unknown, because a wrong zero or
  /// a few seconds is more likely than a genuine clip.
  static const int minimumTrustedDurationSeconds = 20;

  static int minimumBytesFor(Duration? duration) {
    final seconds = duration?.inSeconds ?? 0;
    if (seconds < minimumTrustedDurationSeconds) return absoluteFloorBytes;
    final expected = seconds * minimumBytesPerSecond;
    return expected > absoluteFloorBytes ? expected : absoluteFloorBytes;
  }

  static bool isUsable({required int bytes, Duration? duration}) {
    if (bytes < absoluteFloorBytes) return false;
    return bytes >= minimumBytesFor(duration);
  }

  /// A one-line reason, used in logs and in the failure the user sees.
  static String rejectionReason({required int bytes, Duration? duration}) {
    final needed = minimumBytesFor(duration);
    final seconds = duration?.inSeconds ?? 0;
    if (seconds >= minimumTrustedDurationSeconds) {
      return 'downloaded $bytes bytes for a $seconds second track, which needs at '
          'least $needed bytes to be audio';
    }
    return 'downloaded $bytes bytes, below the $needed byte floor';
  }
}
