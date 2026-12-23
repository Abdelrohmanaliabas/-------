import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/offline_store.dart';
import 'package:mazikty/domain/models/song.dart';

Song _song(String id, {String title = 'أغنية', String artist = 'فنان'}) => Song(
      id: id,
      title: title,
      artist: artist,
      album: 'ألبوم',
      artworkUrl: '',
      audioUrl: '',
      duration: const Duration(minutes: 3),
      genre: 'بوب عربي',
    );

/// Writes a fake audio payload and reports progress, the same shape as the real
/// downloader.
Future<Duration> _fakeDownloader(
  Song song,
  File target, {
  void Function(double progress)? onProgress,
}) async {
  onProgress?.call(0.5);
  final sink = target.openWrite();
  // A realistic size for a three minute track: the store rejects anything
  // smaller than the duration can justify, which is the point of the guard.
  sink.add(List<int>.filled(800 * 1024, 7));
  await sink.flush();
  await sink.close();
  onProgress?.call(1);
  return const Duration(minutes: 3);
}

void main() {
  late Directory dir;
  late MemoryKeyValueStore kv;

  OfflineStore build({int quota = OfflineStore.defaultQuotaBytes}) => OfflineStore(
        keyValueStore: kv,
        directoryProvider: () async => dir,
        downloader: _fakeDownloader,
        quotaBytes: quota,
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mazikty_offline_test');
    kv = MemoryKeyValueStore();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('saves a played track and finds it again by song id', () async {
    final store = build();
    await store.autoSave(_song('yt_abc'), source: 'youtube');

    expect(await store.has('yt_abc'), isTrue);
    final path = await store.pathFor('yt_abc');
    expect(path, isNotNull);
    expect(File(path!).existsSync(), isTrue);
    expect(path.endsWith('.m4a'), isTrue);
  });

  test('index survives a restart and drops files that vanished', () async {
    final first = build();
    await first.autoSave(_song('yt_one'), source: 'youtube');
    await first.autoSave(_song('yt_two'), source: 'youtube');

    // Second instance over the same storage: the index is re-read from disk.
    final second = build();
    final songs = await second.songs();
    expect(songs.map((s) => s.id).toSet(), {'yt_one', 'yt_two'});
    expect(songs.every((s) => s.isDownloaded), isTrue);

    final path = await second.pathFor('yt_one');
    await File(path!).delete();
    final third = build();
    expect(await third.has('yt_one'), isFalse);
    expect(await third.has('yt_two'), isTrue);
  });

  test('evicts the least recently played track when over budget', () async {
    // Room for roughly two 800 KB files.
    final store = build(quota: 1800 * 1024);
    await store.save(_song('a'), source: 'youtube');
    await store.save(_song('b'), source: 'youtube');
    await store.touch('a'); // a is now the most recent
    await store.save(_song('c'), source: 'youtube');

    expect(await store.has('b'), isFalse, reason: 'oldest unpinned should go first');
    expect(await store.has('a'), isTrue);
    expect(await store.has('c'), isTrue);
    expect(await store.totalBytes(), lessThanOrEqualTo(1800 * 1024));
  });

  test('pinned tracks are never evicted', () async {
    final store = build(quota: 1800 * 1024);
    await store.save(_song('keep'), source: 'youtube', pinned: true);
    await store.save(_song('b'), source: 'youtube');
    await store.save(_song('c'), source: 'youtube');

    expect(await store.has('keep'), isTrue);
    expect(await store.has('b'), isFalse);
  });

  test('delete removes both the row and the file', () async {
    final store = build();
    final saved = await store.save(_song('gone'), source: 'youtube');
    final path = saved!.localFilePath!;
    await store.delete('gone');
    expect(await store.has('gone'), isFalse);
    expect(File(path).existsSync(), isFalse);
  });

  test('a downloader that fails leaves no row and no file behind', () async {
    final store = OfflineStore(
      keyValueStore: kv,
      directoryProvider: () async => dir,
      downloader: (song, target, {onProgress}) async {
        target.writeAsBytesSync(List<int>.filled(2048, 1));
        throw const FileSystemException('network down');
      },
    );
    final saved = await store.save(_song('bad'), source: 'youtube');
    expect(saved, isNull);
    expect(await store.has('bad'), isFalse);
    expect(dir.listSync().whereType<File>(), isEmpty);
  });
}
