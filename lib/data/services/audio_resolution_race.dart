import 'dart:async';

import 'package:flutter/foundation.dart';

import 'audio_url_guard.dart';
import 'resolved_audio_info.dart';

/// One way of finding audio for a song.
///
/// [prefersDirect] says what a result from this lane is worth: a lane that
/// returns a URL the player can open as-is wins outright, while a lane that
/// only finds a video id has to wait for the direct lanes to give up, because
/// the video id still needs a stream resolved through the local proxy.
class AudioResolutionLane {
  AudioResolutionLane({
    required this.label,
    required this.run,
    required this.deadline,
    required this.prefersDirect,
  });

  final String label;
  final Future<ResolvedAudioInfo?> Function() run;
  final Duration deadline;
  final bool prefersDirect;
}

/// Runs every source at the same time and takes the first genuinely playable
/// result.
///
/// The app used to try the sources one after another, each waiting for the
/// previous one to time out. One track in his log spent four seconds on
/// Albumaty, four on SoundCloud, fifteen on a YouTube preload, then another
/// thirty in the proxy before the direct MP3 that had been available at the
/// start was finally played. Nothing here waits for a loser.
class AudioResolutionRace {
  AudioResolutionRace({
    this.directGrace = defaultDirectGrace,
    this.hardDeadline = defaultHardDeadline,
    this.excludedVideoIds = const <String>{},
  });

  /// How long a video id in hand waits for a direct URL to beat it.
  static const Duration defaultDirectGrace = Duration(milliseconds: 1200);

  /// Nothing waits longer than this for any source.
  static const Duration defaultHardDeadline = Duration(milliseconds: 3000);

  final Duration directGrace;
  final Duration hardDeadline;

  /// Video ids already known to be unavailable for this track.
  final Set<String> excludedVideoIds;

  /// Lanes that ran out of time, in the order they did.
  final List<String> timedOut = <String>[];

  /// Lanes that threw.
  final List<String> failed = <String>[];

  /// The lane that produced the result, for logs.
  String? winnerLabel;

  final Completer<ResolvedAudioInfo?> _done = Completer<ResolvedAudioInfo?>();
  String? _candidateLabel;
  int _directOutstanding = 0;
  int _outstanding = 0;
  bool _graceElapsed = false;
  Timer? _graceTimer;
  Timer? _hardTimer;
  ResolvedAudioInfo? _videoCandidate;

  bool get isSettled => _done.isCompleted;

  Future<ResolvedAudioInfo?> run(List<AudioResolutionLane> lanes) {
    if (lanes.isEmpty) return Future<ResolvedAudioInfo?>.value(null);
    _outstanding = lanes.length;
    for (final lane in lanes) {
      if (lane.prefersDirect) _directOutstanding++;
    }
    for (final lane in lanes) {
      unawaited(_drive(lane));
    }
    _hardTimer = Timer(hardDeadline, () {
      if (isSettled) return;
      if (_videoCandidate != null) {
        _settle(_videoCandidate);
      } else {
        debugPrint('⏱ No source answered within ${hardDeadline.inMilliseconds}ms');
        _settle(null);
      }
    });
    return _done.future;
  }

  Future<void> _drive(AudioResolutionLane lane) async {
    try {
      final info = await lane.run().timeout(lane.deadline);
      if (isSettled) return;
      if (info == null) return;
      _offer(lane, info);
    } on TimeoutException {
      // A loser must not report its timeout as if it mattered.
      if (!isSettled) {
        timedOut.add(lane.label);
        debugPrint('⏱ ${lane.label} passed its '
            '${lane.deadline.inMilliseconds}ms deadline; ignored');
      }
    } catch (e) {
      if (!isSettled) {
        failed.add(lane.label);
        debugPrint('${lane.label} could not resolve audio: $e');
      }
    } finally {
      _outstanding--;
      if (lane.prefersDirect) _directOutstanding--;
      _maybeFinish();
    }
  }

  void _offer(AudioResolutionLane lane, ResolvedAudioInfo info) {
    final hasDirectUrl = AudioUrlGuard.isPlayable(info.url);
    if (hasDirectUrl) {
      winnerLabel = lane.label;
      _settle(info);
      return;
    }

    final videoId = info.videoId?.value;
    if (videoId != null && videoId.isNotEmpty) {
      if (excludedVideoIds.contains(videoId)) {
        debugPrint('${lane.label} returned $videoId, which already failed; '
            'not using it');
        return;
      }
      if (_videoCandidate == null) {
        _videoCandidate = info;
        _candidateLabel = lane.label;
        _graceTimer = Timer(directGrace, () {
          _graceElapsed = true;
          _maybeFinish();
        });
      }
      _maybeFinish();
      return;
    }

    // A result with neither a usable URL nor a video id is not a result.
    debugPrint('${lane.label} returned neither a playable URL nor a video id');
  }

  void _maybeFinish() {
    if (isSettled) return;
    final candidate = _videoCandidate;
    if (candidate != null) {
      final directStillRunning = _directOutstanding > 0 && !_graceElapsed;
      if (!directStillRunning) {
        winnerLabel = _candidateLabel ?? candidate.source;
        _settle(candidate);
        return;
      }
    }
    if (_outstanding <= 0) {
      _settle(candidate);
    }
  }

  void _settle(ResolvedAudioInfo? info) {
    if (isSettled) return;
    _graceTimer?.cancel();
    _hardTimer?.cancel();
    _done.complete(info);
  }
}
