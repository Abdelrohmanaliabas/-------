import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/arabic_text.dart';
import 'audio_file_validator.dart';
import 'audio_url_guard.dart';
import '../../domain/models/song.dart';
import 'song_audio_resolver.dart';

// The lint wants initialising formals, which would rename these public
// constructor parameters. The names are the API, so it is suppressed here.
// ignore_for_file: prefer_initializing_formals

/// Minimal persistence surface so the offline store can be exercised in tests
/// without the shared_preferences plugin.
abstract class KeyValueStore {
  Future<String?> getString(String key);
  Future<void> setString(String key, String value);
}

class SharedPrefsKeyValueStore implements KeyValueStore {
  const SharedPrefsKeyValueStore();

  @override
  Future<String?> getString(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> setString(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }
}

/// In-memory store used by tests.
class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> getString(String key) async => _values[key];

  @override
  Future<void> setString(String key, String value) async {
    _values[key] = value;
  }
}

typedef OfflineDownloader = Future<Duration> Function(
  Song song,
  File target, {
  void Function(double progress)? onProgress,
});

/// One saved track on disk.
class OfflineEntry {
  final String songId;
  final String filePath;
  final int bytes;
  final String source;
  final DateTime savedAt;
  final DateTime lastPlayedAt;
  final bool pinned;
  final Map<String, dynamic> songJson;

  const OfflineEntry({
    required this.songId,
    required this.filePath,
    required this.bytes,
    required this.source,
    required this.savedAt,
    required this.lastPlayedAt,
    required this.pinned,
    required this.songJson,
  });

  OfflineEntry copyWith({
    String? filePath,
    int? bytes,
    String? source,
    DateTime? savedAt,
    DateTime? lastPlayedAt,
    bool? pinned,
    Map<String, dynamic>? songJson,
  }) {
    return OfflineEntry(
      songId: songId,
      filePath: filePath ?? this.filePath,
      bytes: bytes ?? this.bytes,
      source: source ?? this.source,
      savedAt: savedAt ?? this.savedAt,
      lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
      pinned: pinned ?? this.pinned,
      songJson: songJson ?? this.songJson,
    );
  }

  Map<String, dynamic> toJson() => {
        'songId': songId,
        'filePath': filePath,
        'bytes': bytes,
        'source': source,
        'savedAt': savedAt.toIso8601String(),
        'lastPlayedAt': lastPlayedAt.toIso8601String(),
        'pinned': pinned,
        'song': songJson,
      };

  static OfflineEntry? fromJson(Map<String, dynamic> json) {
    final songId = json['songId'] as String?;
    final filePath = json['filePath'] as String?;
    final song = json['song'];
    if (songId == null || filePath == null || song is! Map<String, dynamic>) {
      return null;
    }
    return OfflineEntry(
      songId: songId,
      filePath: filePath,
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      source: json['source'] as String? ?? 'unknown',
      savedAt: DateTime.tryParse(json['savedAt'] as String? ?? '') ?? DateTime.now(),
      lastPlayedAt: DateTime.tryParse(json['lastPlayedAt'] as String? ?? '') ?? DateTime.now(),
      pinned: json['pinned'] as bool? ?? false,
      songJson: song,
    );
  }
}

/// Owns every audio file this app keeps on the device.
///
/// Design decisions, all of which the UI relies on:
///  * A song is stored once, keyed by its id, in `<app documents>/mazikty_offline`.
///    Nothing is keyed by title, so two different tracks that share a title can
///    both be kept, and a rename upstream cannot orphan a file.
///  * The index is the source of truth. A file with no index row is invisible to
///    the app and is deleted the next time the store sweeps the directory.
///  * The library has a byte budget ([quotaBytes]). When it is exceeded the
///    least-recently-played unpinned track goes first. Pinned tracks are never
///    evicted by the store; the user deletes those himself.
///  * Saving happens on a single sequential queue so playing fast cannot open
///    twenty sockets at once.
class OfflineStore {
  OfflineStore({
    KeyValueStore? keyValueStore,
    Future<Directory> Function()? directoryProvider,
    OfflineDownloader? downloader,
    int quotaBytes = defaultQuotaBytes,
  })  : _kv = keyValueStore ?? const SharedPrefsKeyValueStore(),
        _directoryProvider = directoryProvider ?? _defaultDirectory,
        _downloader = downloader ?? SongAudioResolver.downloadAudioStreamToFile,
        _quotaBytes = quotaBytes;

  static final OfflineStore instance = OfflineStore();

  static const String indexKey = 'mazikty_offline_index_v2';
  static const String legacyKey = 'mazikty_downloaded_songs';
  static const int defaultQuotaBytes = 3 * 1024 * 1024 * 1024;

  static Future<Directory> _defaultDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory('${docs.path}/mazikty_offline');
  }

  final KeyValueStore _kv;
  final Future<Directory> Function() _directoryProvider;
  final OfflineDownloader _downloader;
  final int _quotaBytes;

  final Map<String, OfflineEntry> _entries = {};
  final Set<String> _inFlight = {};
  final StreamController<Map<String, double>> _progress =
      StreamController<Map<String, double>>.broadcast();
  final Map<String, double> _currentProgress = {};

  Directory? _dir;

  /// Why the last save failed, in words the UI can show.
  String? lastError;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _queue = Future<void>.value();

  Stream<Map<String, double>> get progressStream => _progress.stream;
  Map<String, double> get currentProgress => Map.unmodifiable(_currentProgress);
  int get quotaBytes => _quotaBytes;

  Future<Directory> _directory() async {
    final cached = _dir;
    if (cached != null) return cached;
    final dir = await _directoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _dir = dir;
    return dir;
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await _kv.getString(indexKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              final entry = OfflineEntry.fromJson(item);
              if (entry != null) _entries[entry.songId] = entry;
            }
          }
        }
      }
      await _dropMissingFiles();
      await _migrateLegacy();
    } catch (e) {
      debugPrint('OfflineStore load error: $e');
    }
    _loaded = true;
    await _persist();
  }

  Future<void> _dropMissingFiles() async {
    final missing = <String>[];
    for (final entry in _entries.values) {
      if (!File(entry.filePath).existsSync()) missing.add(entry.songId);
    }
    for (final id in missing) {
      _entries.remove(id);
    }
  }

  /// Adopts files downloaded by the previous version of the app, which kept its
  /// list in a separate preferences key and named files after the song id.
  Future<void> _migrateLegacy() async {
    if (_entries.isNotEmpty) return;
    final raw = await _kv.getString(legacyKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is! Map<String, dynamic>) continue;
        final song = Song.fromJson(item);
        final path = song.localFilePath;
        if (path == null || path.isEmpty) continue;
        final file = File(path);
        if (!file.existsSync()) continue;
        _entries[song.id] = OfflineEntry(
          songId: song.id,
          filePath: path,
          bytes: file.lengthSync(),
          source: 'legacy',
          savedAt: DateTime.now(),
          lastPlayedAt: DateTime.now(),
          pinned: true,
          songJson: song.toJson(),
        );
      }
    } catch (e) {
      debugPrint('OfflineStore legacy migration error: $e');
    }
  }

  Future<void> _persist() async {
    try {
      final payload = jsonEncode(_entries.values.map((e) => e.toJson()).toList());
      await _kv.setString(indexKey, payload);
    } catch (e) {
      debugPrint('OfflineStore persist error: $e');
    }
  }

  // ---------------------------------------------------------------- reads

  Future<List<Song>> songs() async {
    await ensureLoaded();
    final list = _entries.values.toList()
      ..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
    return list.map((e) {
      final song = Song.fromJson(e.songJson);
      return song.copyWith(
        isDownloaded: true,
        localFilePath: e.filePath,
        isDownloadable: true,
      );
    }).toList();
  }

  Future<bool> has(String songId) async {
    await ensureLoaded();
    final entry = _entries[songId];
    if (entry == null) return false;
    return File(entry.filePath).existsSync();
  }

  Future<String?> pathFor(String songId) async {
    await ensureLoaded();
    final entry = _entries[songId];
    if (entry == null) return null;
    return File(entry.filePath).existsSync() ? entry.filePath : null;
  }

  /// Looks for a file saved under the old naming scheme (id only, `.mp3`).
  Future<String?> legacyPathFor(Song song) async {
    final dir = await _directory();
    final candidates = <String>[
      ArabicText.slug(song.id),
      song.id.replaceAll(RegExp(r'[^\w\s]+'), '_'),
    ];
    for (final name in candidates) {
      for (final ext in const ['mp3', 'm4a', 'mp4', 'webm', 'opus', 'aac']) {
        final file = File('${dir.path}/$name.$ext');
        if (file.existsSync()) return file.path;
      }
    }
    return null;
  }

  /// The saved cover for a track, if one was cached. Used by the notification so
  /// the artwork still appears with no connection.
  String? cachedArtworkPathSync(String songId) {
    final dir = _dir;
    if (dir == null) return null;
    final file = File('${dir.path}/art/${ArabicText.slug(songId)}.jpg');
    return file.existsSync() ? file.path : null;
  }

  /// Best effort: a cover that fails to download must never fail the save.
  Future<String?> _cacheArtwork(Song song, Directory dir) async {
    final url = song.artworkUrl.trim();
    if (!AudioUrlGuard.isPlayable(url)) return null;
    final target = File('${dir.path}/art/${ArabicText.slug(song.id)}.jpg');
    try {
      if (await target.exists() && await target.length() > 1024) return target.path;
      final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 6));
      if (response.statusCode == 200 && response.bodyBytes.length > 1024) {
        await target.parent.create(recursive: true);
        await target.writeAsBytes(response.bodyBytes);
        return target.path;
      }
    } catch (e) {
      debugPrint('OfflineStore artwork cache failed for "${song.title}": $e');
    }
    return null;
  }

  Future<int> totalBytes() async {
    await ensureLoaded();
    return _entries.values.fold<int>(0, (sum, e) => sum + e.bytes);
  }

  Future<List<OfflineEntry>> entries() async {
    await ensureLoaded();
    return _entries.values.toList()
      ..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
  }

  // ---------------------------------------------------------------- writes

  String _extensionFor(String source) {
    switch (source) {
      case 'youtube':
      case 'youtube_direct':
      case 'innertube':
        return 'm4a';
      case 'soundcloud_full':
        return 'mp3';
      default:
        return 'mp3';
    }
  }

  /// Saves [song] for offline playback. Returns the saved song, or null when the
  /// audio could not be resolved.
  Future<Song?> save(Song song, {String source = 'manual', bool pinned = false}) {
    final completer = Completer<Song?>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _save(song, source: source, pinned: pinned));
      } catch (e) {
        debugPrint('OfflineStore save error for "${song.title}": $e');
        completer.complete(null);
      }
    });
    return completer.future;
  }

  /// Called when a track starts playing. Every played track ends up on disk
  /// unless it is already there, so replaying it later needs no network.
  Future<void> autoSave(Song song, {String source = 'stream'}) async {
    await ensureLoaded();
    final existing = _entries[song.id];
    if (existing != null && File(existing.filePath).existsSync()) {
      await touch(song.id);
      return;
    }
    if (_inFlight.contains(song.id)) return;
    await save(song, source: source);
  }

  Future<Song?> _save(Song song, {required String source, required bool pinned}) async {
    await ensureLoaded();
    if (_inFlight.contains(song.id)) return null;
    _inFlight.add(song.id);
    _currentProgress[song.id] = 0.02;
    _progress.add(Map<String, double>.from(_currentProgress));
    File? target;
    try {
      final dir = await _directory();
      final ext = _extensionFor(source);
      target = File('${dir.path}/${ArabicText.slug(song.id)}.$ext');
      if (await target.exists()) {
        await target.delete();
      }
      final duration = await _downloader(
        song,
        target,
        onProgress: (value) {
          _currentProgress[song.id] = value.clamp(0.0, 1.0);
          _progress.add(Map<String, double>.from(_currentProgress));
        },
      );
      final bytes = await target.length();
      final expected = duration.inSeconds > 0 ? duration : song.duration;
      if (!AudioFileValidator.isUsable(bytes: bytes, duration: expected)) {
        // Say exactly what arrived and why it is not the track, then leave no
        // half-file behind. The previous version threw an exception whose path
        // was empty, which read like a missing destination when the real
        // problem was a 13 KB download for a four minute song.
        lastError = 'تعذر حفظ "${song.title}" - '
            '${AudioFileValidator.rejectionReason(bytes: bytes, duration: expected)}';
        debugPrint('OfflineStore rejected "${song.title}" at $target: $lastError');
        await target.delete();
        // The stream URL that produced this is cached and would produce the same
        // junk again; drop it so the next attempt resolves fresh.
        SongAudioResolver.clearCache(song);
        return null;
      }
      final saved = song.copyWith(
        isDownloaded: true,
        localFilePath: target.path,
        duration: duration.inSeconds > 0 ? duration : song.duration,
      );
      final now = DateTime.now();
      _entries[song.id] = OfflineEntry(
        songId: song.id,
        filePath: target.path,
        bytes: bytes,
        source: source,
        savedAt: now,
        lastPlayedAt: now,
        pinned: pinned || song.isFavorite,
        songJson: saved.toJson(),
      );
      await _persist();
      await enforceQuota(keep: song.id);
      await _cacheArtwork(saved, dir);
      return saved;
    } on FileSystemException catch (e) {
      // Out of space: make room once and try again.
      if (target != null && await target.exists()) {
        try {
          await target.delete();
        } catch (_) {}
      }
      debugPrint('OfflineStore storage error for "${song.title}": $e');
      final freed = await _evictUntil(0, keep: song.id);
      if (!freed) return null;
      try {
        final dir = await _directory();
        final retryTarget =
            File('${dir.path}/${ArabicText.slug(song.id)}.${_extensionFor(source)}');
        final duration = await _downloader(song, retryTarget);
        final bytes = await retryTarget.length();
        final saved = song.copyWith(
          isDownloaded: true,
          localFilePath: retryTarget.path,
          duration: duration.inSeconds > 0 ? duration : song.duration,
        );
        final now = DateTime.now();
        _entries[song.id] = OfflineEntry(
          songId: song.id,
          filePath: retryTarget.path,
          bytes: bytes,
          source: source,
          savedAt: now,
          lastPlayedAt: now,
          pinned: pinned,
          songJson: saved.toJson(),
        );
        await _persist();
        return saved;
      } catch (retryError) {
        debugPrint('OfflineStore retry failed for "${song.title}": $retryError');
        try {
          final dir = await _directory();
          final leftover =
              File('${dir.path}/${ArabicText.slug(song.id)}.${_extensionFor(source)}');
          if (await leftover.exists()) await leftover.delete();
        } catch (_) {}
        return null;
      }
    } catch (e) {
      if (target != null && await target.exists()) {
        try {
          await target.delete();
        } catch (_) {}
      }
      debugPrint('OfflineStore save failed for "${song.title}": $e');
      return null;
    } finally {
      _inFlight.remove(song.id);
      _currentProgress.remove(song.id);
      _progress.add(Map<String, double>.from(_currentProgress));
    }
  }

  Future<void> touch(String songId) async {
    final entry = _entries[songId];
    if (entry == null) return;
    _entries[songId] = entry.copyWith(lastPlayedAt: DateTime.now());
    await _persist();
  }

  Future<void> setPinned(String songId, bool pinned) async {
    await ensureLoaded();
    final entry = _entries[songId];
    if (entry == null) return;
    _entries[songId] = entry.copyWith(pinned: pinned);
    await _persist();
    if (!pinned) await enforceQuota();
  }

  Future<void> delete(String songId) async {
    await ensureLoaded();
    final entry = _entries.remove(songId);
    if (entry == null) return;
    try {
      final file = File(entry.filePath);
      if (await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('OfflineStore delete error: $e');
    }
    await _persist();
  }

  /// Evicts least-recently-played, unpinned tracks until the library fits inside
  /// its budget. [keep] is never evicted.
  Future<void> enforceQuota({String? keep}) async {
    await ensureLoaded();
    await _evictUntil(_quotaBytes, keep: keep);
  }

  Future<bool> _evictUntil(int budget, {String? keep}) async {
    var total = _entries.values.fold<int>(0, (sum, e) => sum + e.bytes);
    if (total <= budget) return true;
    final victims = _entries.values
        .where((e) => !e.pinned && e.songId != keep)
        .toList()
      ..sort((a, b) => a.lastPlayedAt.compareTo(b.lastPlayedAt));
    var evicted = false;
    for (final victim in victims) {
      if (total <= budget) break;
      _entries.remove(victim.songId);
      total -= victim.bytes;
      evicted = true;
      try {
        final file = File(victim.filePath);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    if (evicted) await _persist();
    return evicted;
  }

  /// Deletes files in the library directory that no index row points at.
  Future<int> sweepOrphanFiles() async {
    await ensureLoaded();
    final dir = await _directory();
    final known = _entries.values.map((e) => e.filePath).toSet();
    var removed = 0;
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        if (known.contains(entity.path)) continue;
        if (entity.path.endsWith('.part')) {
          try {
            await entity.delete();
            removed++;
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('OfflineStore sweep error: $e');
    }
    return removed;
  }
}
