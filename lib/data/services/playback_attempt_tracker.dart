/// Keeps a track from retrying itself forever.
///
/// When a video id is unavailable, resolving again happily returns the same id,
/// preloading it fails again, and the app loops: the log showed the same
/// fallback cycle five times for one song. Two things stop that - a budget of
/// attempts per track, and a memory of ids that have already failed, so a
/// fallback search cannot hand back the id it just rejected.
class PlaybackAttemptTracker {
  PlaybackAttemptTracker({this.maxAttempts = 3});

  final int maxAttempts;

  final Map<String, int> _attempts = {};
  final Map<String, Set<String>> _failedVideoIds = {};

  int attemptsFor(String songId) => _attempts[songId] ?? 0;

  bool canAttempt(String songId) => attemptsFor(songId) < maxAttempts;

  /// Ids this track has already failed on. The resolver uses it to refuse a
  /// candidate before it can waste another attempt.
  Set<String> failedVideoIds(String songId) =>
      Set<String>.unmodifiable(_failedVideoIds[songId] ?? const <String>{});

  bool hasFailed(String songId, String? videoId) {
    if (videoId == null || videoId.isEmpty) return false;
    return _failedVideoIds[songId]?.contains(videoId) ?? false;
  }

  /// Records one failed attempt for a track, and the id that failed if there was
  /// one. Returns how many attempts are left.
  int recordFailure(String songId, {String? videoId}) {
    final next = attemptsFor(songId) + 1;
    _attempts[songId] = next;
    if (videoId != null && videoId.isNotEmpty) {
      (_failedVideoIds[songId] ??= <String>{}).add(videoId);
    }
    return maxAttempts - next;
  }

  /// Called when the user asks for this track again, or when it starts playing
  /// successfully: a fresh request deserves a fresh budget.
  void reset(String songId) {
    _attempts.remove(songId);
    _failedVideoIds.remove(songId);
  }

  void resetAll() {
    _attempts.clear();
    _failedVideoIds.clear();
  }
}
