import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/offline_store.dart';
import 'package:mazikty/data/services/playback_auto_save.dart';
import 'package:mazikty/domain/models/song.dart';

Song _song(String id) => Song(
      id: id,
      title: 'أغنية',
      artist: 'فنان',
      album: 'ألبوم',
      artworkUrl: '',
      audioUrl: '',
      duration: const Duration(minutes: 3),
      genre: 'بوب عربي',
    );

/// The same shape as the real downloader, without the network.
Future<Duration> _fakeDownloader(
  Song song,
  File target, {
  void Function(double progress)? onProgress,
}) async {
  onProgress?.call(0.5);
  final sink = target.openWrite();
  sink.add(List<int>.filled(800 * 1024, 7));
  await sink.flush();
  await sink.close();
  onProgress?.call(1);
  return const Duration(minutes: 3);
}

void main() {
  group('PlaybackAutoSave', () {
    test('a track that is only two seconds in is not saved yet', () async {
      final positions = StreamController<Duration>();
      var fired = 0;
      final trigger = PlaybackAutoSave(onReady: () => fired++);

      trigger.watch(positions.stream);
      positions.add(const Duration(seconds: 1));
      positions.add(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(fired, 0);
      expect(trigger.hasFired, isFalse);
      await positions.close();
      await trigger.cancel();
    });

    test('it fires once, at the threshold, and not again', () async {
      final positions = StreamController<Duration>();
      var fired = 0;
      final trigger = PlaybackAutoSave(onReady: () => fired++);

      trigger.watch(positions.stream);
      positions.add(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fired, 0);

      positions.add(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fired, 1);

      positions.add(const Duration(seconds: 9));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fired, 1);
      await positions.close();
      await trigger.cancel();
    });

    test('a new track replaces the old watch', () async {
      final first = StreamController<Duration>();
      final second = StreamController<Duration>();
      var fired = 0;
      final trigger = PlaybackAutoSave(onReady: () => fired++);

      trigger.watch(first.stream);
      trigger.watch(second.stream);

      first.add(const Duration(seconds: 30));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fired, 0);

      second.add(const Duration(seconds: 6));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fired, 1);

      await first.close();
      await second.close();
      await trigger.cancel();
    });
  });

  group('the offline save after real playback', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mazikty_auto_save_test');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('a track listened to past the threshold ends up saved on disk',
        () async {
      final store = OfflineStore(
        keyValueStore: MemoryKeyValueStore(),
        directoryProvider: () async => dir,
        downloader: _fakeDownloader,
      );
      final positions = StreamController<Duration>();
      final song = _song('yt_playback_1');

      final trigger = PlaybackAutoSave(
        onReady: () => unawaited(store.autoSave(song, source: 'soundcloud_full')),
      );
      trigger.watch(positions.stream);

      positions.add(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await store.has(song.id), isFalse);

      positions.add(const Duration(seconds: 6));
      // The save is queued behind the store's own work queue.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(await store.has(song.id), isTrue);
      final path = await store.pathFor(song.id);
      expect(path, isNotNull);
      expect(File(path!).existsSync(), isTrue);

      await positions.close();
      await trigger.cancel();
    });
  });
}
