import 'dart:async';
import 'dart:io';

import '../../core/utils/app_exceptions.dart';
import '../../domain/models/song.dart';
import 'offline_store.dart';

/// Public surface the rest of the app uses for offline audio.
///
/// The storage engine lives in [OfflineStore]; this class keeps the API the
/// player, the downloads screen and the favourites flow already call, so the
/// behaviour can change without touching every call site.
class DownloadService {
  DownloadService({OfflineStore? store}) : _store = store ?? OfflineStore.instance;

  final OfflineStore _store;

  Stream<Map<String, double>> get progressStream => _store.progressStream;
  Map<String, double> get currentProgress => _store.currentProgress;
  int get quotaBytes => _store.quotaBytes;

  /// Path of a saved copy of [song], or null when there is none.
  static Future<String?> findOfflinePathForSong(Song song) async {
    if (song.localFilePath != null &&
        song.localFilePath!.isNotEmpty &&
        await _exists(song.localFilePath!)) {
      return song.localFilePath;
    }
    final store = OfflineStore.instance;
    final indexed = await store.pathFor(song.id);
    if (indexed != null) return indexed;
    return store.legacyPathFor(song);
  }

  static Future<bool> _exists(String path) async {
    try {
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  Future<List<Song>> getDownloadedSongs() => _store.songs();

  Future<bool> isSongDownloaded(String songId) => _store.has(songId);

  Future<int> totalBytes() => _store.totalBytes();

  /// Saves a track because the user asked for it. Pinned, so it is never
  /// evicted to make room for anything else.
  Future<Song?> downloadSong(Song song, {String source = 'manual'}) async {
    final saved = await _store.save(song, source: source, pinned: true);
    if (saved == null) {
      throw DownloadException(
        message: 'تعذر حفظ "${song.title}" على الجهاز. تحقق من المساحة والاتصال.',
      );
    }
    return saved;
  }

  /// Called whenever a track starts playing, so the songs he actually listens to
  /// are the ones that work without a network later.
  Future<void> autoSavePlayed(Song song, {String source = 'stream'}) async {
    try {
      await _store.autoSave(song, source: source);
    } catch (_) {
      // Auto-save must never interrupt playback.
    }
  }

  Future<void> deleteDownloadedSong(String songId) => _store.delete(songId);

  Future<void> setPinned(String songId, bool pinned) => _store.setPinned(songId, pinned);

  Future<void> enforceQuota() => _store.enforceQuota();

  Future<List<OfflineEntry>> entries() => _store.entries();

  Future<void> touch(String songId) => _store.touch(songId);
}
