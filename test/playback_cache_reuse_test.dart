import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/audio_streaming_proxy.dart';
import 'package:mazikty/data/services/offline_store.dart';
import 'package:mazikty/data/services/song_audio_resolver.dart';
import 'package:mazikty/domain/models/song.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// A played YouTube-sourced track must cost exactly one transfer of its audio:
/// the one playback makes. These tests pin the mechanism that does it, by
/// reusing the bytes playback already fetched instead of downloading again.
const String _videoId = 'abcdefghijk';

Song _song() => Song(
      id: 'yt_$_videoId',
      title: 'أغنية',
      artist: 'فنان',
      album: 'ألبوم',
      artworkUrl: '',
      audioUrl: '',
      duration: const Duration(minutes: 3),
      genre: 'بوب عربي',
    );

void main() {
  late Directory cacheDir;
  late Directory storeDir;

  setUp(() async {
    cacheDir = await Directory.systemTemp.createTemp('mazikty_proxy_cache');
    storeDir = await Directory.systemTemp.createTemp('mazikty_store');
    AudioStreamingProxy.debugCacheDirectory = () async => cacheDir;
  });

  tearDown(() async {
    AudioStreamingProxy.debugCacheDirectory = null;
    if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
    if (await storeDir.exists()) await storeDir.delete(recursive: true);
  });

  Future<File> writeCache({int bytes = 800 * 1024}) async {
    final file = File('${cacheDir.path}/$_videoId.m4a');
    final sink = file.openWrite();
    sink.add(List<int>.filled(bytes, 9));
    await sink.flush();
    await sink.close();
    return file;
  }

  group('reusing the bytes playback fetched', () {
    test('the cache is promoted into the offline file instead of refetched',
        () async {
      final cache = await writeCache();
      final target = File('${storeDir.path}/saved.m4a');

      final duration = await AudioStreamingProxy.promoteCachedAudio(
        _videoId,
        target,
        const Duration(minutes: 3),
      );

      expect(duration, const Duration(minutes: 3));
      expect(target.existsSync(), isTrue);
      expect(target.lengthSync(), cache.lengthSync());
      expect(target.readAsBytesSync().first, 9);
      // The cache is copied, not moved, so a seek can still be served from it.
      expect(cache.existsSync(), isTrue);
    });

    test('an incomplete cache is not promoted', () async {
      await writeCache(bytes: 4 * 1024);
      final target = File('${storeDir.path}/saved.m4a');

      final duration = await AudioStreamingProxy.promoteCachedAudio(
        _videoId,
        target,
        const Duration(minutes: 3),
      );

      expect(duration, isNull);
      expect(target.existsSync(), isFalse);
    });

    test('waiting for the playback transfer returns a cache that is already there',
        () async {
      final cache = await writeCache();
      final file = await AudioStreamingProxy.waitForCompletedCache(
        _videoId,
        timeout: const Duration(milliseconds: 200),
      );
      expect(file?.path, cache.path);
    });

    test('waiting gives up when playback never cached the track', () async {
      final file = await AudioStreamingProxy.waitForCompletedCache(
        _videoId,
        timeout: const Duration(milliseconds: 150),
      );
      expect(file, isNull);
    });
  });

  group('a played YouTube-sourced track', () {
    test('is saved from the cache with no download at all', () async {
      final cache = await writeCache();
      final song = _song();
      final target = File('${storeDir.path}/direct.m4a');

      // A yt_ song resolves to its video id without touching the network, so a
      // pass here means the promotion short-circuited before any request.
      final duration = await SongAudioResolver.downloadAudioStreamToFile(
        song,
        target,
      );

      expect(duration, song.duration);
      expect(target.existsSync(), isTrue);
      expect(target.lengthSync(), cache.lengthSync());
    });

    test('lands in the offline store and is found by song id', () async {
      await writeCache();
      final song = _song();
      final store = OfflineStore(
        keyValueStore: MemoryKeyValueStore(),
        directoryProvider: () async => storeDir,
      );

      await store.autoSave(song, source: 'youtube');

      expect(await store.has(song.id), isTrue);
      final path = await store.pathFor(song.id);
      expect(path, isNotNull);
      expect(File(path!).lengthSync(), 800 * 1024);
    });

    test('a resolved result skips the resolver entirely', () async {
      final cache = await writeCache();
      final target = File('${storeDir.path}/resolved.m4a');

      final duration = await SongAudioResolver.downloadAudioStreamToFile(
        _song(),
        target,
        resolved: ResolvedAudioInfo(
          url: '',
          source: 'innertube',
          duration: const Duration(minutes: 3),
          videoId: VideoId(_videoId),
        ),
      );

      expect(duration, const Duration(minutes: 3));
      expect(target.lengthSync(), cache.lengthSync());
    });
  });
}
