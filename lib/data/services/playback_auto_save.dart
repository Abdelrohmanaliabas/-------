import 'dart:async';

/// Turns "this track is really being listened to" into one offline save.
///
/// The save used to start at second zero. That competed for the same connection
/// with the first bytes of the track he was waiting to hear, and it saved tracks
/// he skipped after two seconds. Waiting for playback to actually advance fixes
/// both, and it is also the honest meaning of "every song he plays is saved".
class PlaybackAutoSave {
  PlaybackAutoSave({
    this.afterSeconds = defaultAfterSeconds,
    required this.onReady,
  });

  /// Five seconds of playback: long enough to be a real listen, short enough
  /// that a track he leaves playing is on disk before he thinks about it.
  static const int defaultAfterSeconds = 5;

  final int afterSeconds;
  final void Function() onReady;

  StreamSubscription<Duration>? _subscription;
  bool _fired = false;

  bool get hasFired => _fired;

  /// Watches [positions] until the track has played far enough, then calls
  /// [onReady] exactly once.
  void watch(Stream<Duration> positions) {
    unawaited(_subscription?.cancel());
    _subscription = null;
    _fired = false;
    _subscription = positions.listen((position) {
      if (_fired) return;
      if (position.inSeconds < afterSeconds) return;
      _fired = true;
      unawaited(_subscription?.cancel());
      _subscription = null;
      onReady();
    });
  }

  Future<void> cancel() async {
    await _subscription?.cancel();
    _subscription = null;
  }
}
