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
<<<<<<< HEAD
    try {
      bool isValidAudioFile(String path) {
        final f = File(path);
        if (!f.existsSync()) return false;
        // Purge invalid/empty 0-byte files
        if (f.lengthSync() < 10240) {
          try {
            f.deleteSync();
          } catch (_) {}
          return false;
        }
        return true;
      }

      // 1. Explicit localFilePath
      if (song.localFilePath != null &&
          song.localFilePath!.isNotEmpty &&
          isValidAudioFile(song.localFilePath!)) {
        return song.localFilePath;
      }

      final docsDir = await getApplicationDocumentsDirectory();
      final offlineDir = Directory('${docsDir.path}/mazikty_offline');
      if (!await offlineDir.exists()) return null;

      // 2. By sanitized song ID
      final idSanitized = song.id.replaceAll(RegExp(r'[^\w\s]+'), '_');
      final idPath = '${offlineDir.path}/$idSanitized.mp3';
      if (isValidAudioFile(idPath)) return idPath;

      // 3. By sanitized title & artist
      final titleArtist = '${song.title}_${song.artist}'.replaceAll(RegExp(r'[^\w\s\u0600-\u06FF]+'), '_').trim();
      final titleArtistPath = '${offlineDir.path}/$titleArtist.mp3';
      if (isValidAudioFile(titleArtistPath)) return titleArtistPath;

      // 4. By sanitized title alone
      final titleOnly = song.title.replaceAll(RegExp(r'[^\w\s\u0600-\u06FF]+'), '_').trim();
      final titlePath = '${offlineDir.path}/$titleOnly.mp3';
      if (isValidAudioFile(titlePath)) return titlePath;
    } catch (_) {}

    return null;
=======
    if (song.localFilePath != null &&
        song.localFilePath!.isNotEmpty &&
        await _exists(song.localFilePath!)) {
      return song.localFilePath;
    }
    final store = OfflineStore.instance;
    final indexed = await store.pathFor(song.id);
    if (indexed != null) return indexed;
    return store.legacyPathFor(song);
>>>>>>> 49df329666dad3a210d29c88f7fe34533c6ae250
  }

  static Future<bool> _exists(String path) async {
    try {
<<<<<<< HEAD
      final List<dynamic> list = jsonDecode(jsonString);
      final songs = list.map((item) => Song.fromJson(item as Map<String, dynamic>)).toList();

      // Verify files still exist on disk and have valid size (>10KB)
      final validSongs = <Song>[];
      for (final song in songs) {
        if (song.localFilePath != null) {
          final f = File(song.localFilePath!);
          if (f.existsSync() && f.lengthSync() > 10240) {
            validSongs.add(song.copyWith(isDownloaded: true));
          }
        }
      }
      return validSongs;
    } catch (e) {
      debugPrint('Error parsing downloaded songs: $e');
      return [];
=======
      return File(path).existsSync();
    } catch (_) {
      return false;
>>>>>>> 49df329666dad3a210d29c88f7fe34533c6ae250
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
