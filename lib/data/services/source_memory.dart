import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What one source has done on this device lately.
class SourceRecord {
  SourceRecord({
    this.wins = 0,
    this.losses = 0,
    this.consecutiveLosses = 0,
    this.lastAnswerMs = 0,
  });

  int wins;
  int losses;
  int consecutiveLosses;
  int lastAnswerMs;

  Map<String, dynamic> toJson() => {
        'w': wins,
        'l': losses,
        'cl': consecutiveLosses,
        'ms': lastAnswerMs,
      };

  static SourceRecord fromJson(Map<String, dynamic> json) => SourceRecord(
        wins: (json['w'] as num?)?.toInt() ?? 0,
        losses: (json['l'] as num?)?.toInt() ?? 0,
        consecutiveLosses: (json['cl'] as num?)?.toInt() ?? 0,
        lastAnswerMs: (json['ms'] as num?)?.toInt() ?? 0,
      );
}

/// The deadlines one resolve should use, learned from this device.
class ResolutionPlan {
  const ResolutionPlan({
    required this.directGrace,
    required this.hardDeadline,
    required this.deadlines,
    required this.preferredLabel,
    required this.hasHistory,
  });

  /// How long a video id waits for a direct URL to beat it.
  final Duration directGrace;

  /// Nothing waits longer than this.
  final Duration hardDeadline;

  /// Per-source deadlines, keyed by lane label.
  final Map<String, Duration> deadlines;

  /// The lane that won most recently, started first so its request is on the
  /// wire before the others. Null until something has won.
  final String? preferredLabel;

  final bool hasHistory;

  Duration deadlineFor(String label, Duration fallback) =>
      deadlines[label] ?? fallback;
}

/// Remembers which source wins on this device, so every new song does not pay
/// for the same search again.
///
/// The race starts every source at once, which is right the first time and
/// wasteful the hundredth: on his phone one source answers most tracks, and the
/// others only exist to answer the ones it cannot. Two numbers come out of that:
///
///  * the grace a video id waits for a direct URL. When the winner is usually a
///    direct URL, waiting is worth it. When the winner is usually a video id,
///    waiting 1.2s on every new song buys nothing.
///  * the deadline of a source that has lost several times in a row. A source
///    that keeps timing out does not need 2.5s to do it again.
///
/// A source that starts losing gives the preference back: two consecutive
/// losses drop it, and the numbers go back to the cautious defaults.
class SourceMemory {
  SourceMemory({
    Future<String?> Function()? loadRaw,
    Future<void> Function(String value)? saveRaw,
  })  : _loadRaw = loadRaw ?? _sharedPrefsLoad,
        _saveRaw = saveRaw ?? _sharedPrefsSave;

  static SourceMemory instance = SourceMemory();

  static const String storageKey = 'mazikty_source_memory_v1';

  static Future<String?> _sharedPrefsLoad() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(storageKey);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _sharedPrefsSave(String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(storageKey, value);
    } catch (_) {}
  }

  final Future<String?> Function() _loadRaw;
  final Future<void> Function(String value) _saveRaw;

  final Map<String, SourceRecord> _records = <String, SourceRecord>{};
  String? _lastWinner;
  bool _lastWinnerWasDirect = false;
  int _winsSincePersist = 0;
  bool _loaded = false;
  Future<void>? _loading;

  /// Default numbers, used until this device has answered a few tracks.
  static const Duration coldGrace = Duration(milliseconds: 900);
  static const Duration coldHardDeadline = Duration(milliseconds: 3000);

  /// Once something has won here.
  static const Duration warmGraceDirect = Duration(milliseconds: 700);
  static const Duration warmGraceVideo = Duration(milliseconds: 150);
  static const Duration warmHardDeadline = Duration(milliseconds: 2500);

  /// A source that keeps losing gets less time to lose again.
  static const int lossesBeforeShortLeash = 3;
  static const int lossesBeforeVeryShortLeash = 6;
  static const Duration shortLeash = Duration(milliseconds: 1200);
  static const Duration veryShortLeash = Duration(milliseconds: 800);

  /// Two losses in a row and the preference is handed back.
  static const int lossesBeforeLosingPreference = 2;

  bool get hasHistory => _lastWinner != null;
  String? get lastWinner => _lastWinner;
  bool get lastWinnerWasDirect => _lastWinnerWasDirect;

  SourceRecord? recordFor(String label) => _records[label];

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await _loadRaw();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _lastWinner = decoded['last'] as String?;
          _lastWinnerWasDirect = decoded['direct'] == true;
          final records = decoded['records'];
          if (records is Map<String, dynamic>) {
            records.forEach((label, value) {
              if (value is Map<String, dynamic>) {
                _records[label] = SourceRecord.fromJson(value);
              }
            });
          }
        }
      }
    } catch (e) {
      debugPrint('Source memory could not be read: $e');
    } finally {
      _loaded = true;
    }
  }

  String _encode() => jsonEncode({
        'v': 1,
        'last': _lastWinner,
        'direct': _lastWinnerWasDirect,
        'records': _records.map((label, record) => MapEntry(label, record.toJson())),
      });

  /// The numbers to use for one resolve. Synchronous: [ensureLoaded] has already
  /// run by the time a track is resolved.
  ResolutionPlan plan({required Map<String, Duration> defaultDeadlines}) {
    final deadlines = <String, Duration>{};
    defaultDeadlines.forEach((label, fallback) {
      final record = _records[label];
      final consecutive = record?.consecutiveLosses ?? 0;
      if (consecutive >= lossesBeforeVeryShortLeash) {
        deadlines[label] = veryShortLeash;
      } else if (consecutive >= lossesBeforeShortLeash) {
        deadlines[label] = shortLeash;
      } else {
        deadlines[label] = fallback;
      }
    });

    var longest = Duration.zero;
    for (final value in deadlines.values) {
      if (value > longest) longest = value;
    }
    final cap = hasHistory ? warmHardDeadline : coldHardDeadline;
    final fromLanes = longest + const Duration(milliseconds: 300);
    final hard = fromLanes > cap ? cap : fromLanes;

    final Duration grace;
    if (!hasHistory) {
      grace = coldGrace;
    } else if (_lastWinnerWasDirect) {
      grace = warmGraceDirect;
    } else {
      grace = warmGraceVideo;
    }

    return ResolutionPlan(
      directGrace: grace,
      hardDeadline: hard < const Duration(milliseconds: 1500)
          ? const Duration(milliseconds: 1500)
          : hard,
      deadlines: deadlines,
      preferredLabel: _preferredLabel,
      hasHistory: hasHistory,
    );
  }

  /// The lane to start first: the last winner, unless it has started losing.
  String? get _preferredLabel {
    final label = _lastWinner;
    if (label == null) return null;
    final record = _records[label];
    if (record != null && record.consecutiveLosses >= lossesBeforeLosingPreference) {
      return null;
    }
    return label;
  }

  void recordWin(String label, {required bool direct, required int elapsedMs}) {
    final record = _records[label] ??= SourceRecord();
    record.wins++;
    record.consecutiveLosses = 0;
    record.lastAnswerMs = elapsedMs;
    _lastWinner = label;
    _lastWinnerWasDirect = direct;
    _winsSincePersist++;
    // Writing on every track would put a disk write on the path we are trying
    // to make fast; the record only has to be roughly right.
    if (_winsSincePersist >= 5) {
      _winsSincePersist = 0;
      unawaited(persist());
    }
  }

  void recordLoss(String label) {
    final record = _records[label] ??= SourceRecord();
    record.losses++;
    record.consecutiveLosses++;
  }

  Future<void> persist() async {
    try {
      await _saveRaw(_encode());
    } catch (e) {
      debugPrint('Source memory could not be saved: $e');
    }
  }

  /// For tests and for a fresh install.
  void clear() {
    _records.clear();
    _lastWinner = null;
    _lastWinnerWasDirect = false;
    _winsSincePersist = 0;
    _loaded = true;
  }

  @visibleForTesting
  void loadFromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        _lastWinner = decoded['last'] as String?;
        _lastWinnerWasDirect = decoded['direct'] == true;
        final records = decoded['records'];
        if (records is Map<String, dynamic>) {
          records.forEach((label, value) {
            if (value is Map<String, dynamic>) {
              _records[label] = SourceRecord.fromJson(value);
            }
          });
        }
      }
    } catch (_) {}
    _loaded = true;
  }
}
