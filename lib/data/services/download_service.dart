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

  /// Anything smaller than this is an error page or a half-written file, not
  /// audio. It is deleted on sight so a bad file cannot poison playback.
  static const int minimumAudioBytes = 10 * 1024;

  Stream<Map<String, double>> get progressStream => _store.progressStream;
  Map<String, double> get currentProgress => _store.currentProgress;
  int get quotaBytes => _store.quotaBytes;

  static bool _isUsableAudioFile(String path) {
    try {
      final file = File(path);
      if (!file.existsSync()) return false;
      if (file.lengthSync() < minimumAudioBytes) {
        try {
          file.deleteSync();
        } catch (_) {}
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Path of a saved copy of [song], or null when there is none.
  ///
  /// Order: the path already on the song, then the offline index by song id,
  /// then a file saved under the old naming scheme.
  static Future<String?> findOfflinePathForSong(Song song) async {
    final explicit = song.localFilePath;
    if (explicit != null && explicit.isNotEmpty && _isUsableAudioFile(explicit)) {
      return explicit;
    }
    final store = OfflineStore.instance;
    final indexed = await store.pathFor(song.id);
    if (indexed != null && _isUsableAudioFile(indexed)) return indexed;
    final legacy = await store.legacyPathFor(song);
    if (legacy != null && _isUsableAudioFile(legacy)) return legacy;
    return null;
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
