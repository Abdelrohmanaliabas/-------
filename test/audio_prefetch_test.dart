import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/audio_prefetch.dart';
import 'package:mazikty/data/services/audio_streaming_proxy.dart';
import 'package:mazikty/data/services/resolved_audio_info.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  final manifestWarms = <String>[];
  final urlWarms = <String>[];

  setUp(() {
    manifestWarms.clear();
    urlWarms.clear();
    AudioPrefetch.manifestWarmer = (videoId) async {
      manifestWarms.add(videoId);
      return true;
    };
    AudioPrefetch.urlWarmer = (url) async {
      urlWarms.add(url);
      return 1200;
    };
  });

  tearDown(AudioPrefetch.resetWarmers);

  group('prefetching a video id', () {
    test('asks for the manifest and requests no audio bytes at all', () async {
      await AudioPrefetch.warmResolved(
        ResolvedAudioInfo(
          url: '',
          source: 'innertube',
          videoId: VideoId('abcdefghijk'),
        ),
        songId: 'song-1',
      );

      expect(manifestWarms, ['abcdefghijk']);
      expect(urlWarms, isEmpty);
    });

    test('never starts the byte cache, which would download the whole track',
        () async {
      // The real warmer, against a video id that does not exist: whatever the
      // network says, warming a manifest must not begin a byte transfer.
      AudioPrefetch.resetWarmers();
      final before = AudioStreamingProxy.byteCacheStarts;

      await AudioStreamingProxy.warmManifest('abcdefghijk');

      expect(AudioStreamingProxy.byteCacheStarts, before);
    });

    test('the wired default really is the manifest-only warmer', () {
      AudioPrefetch.resetWarmers();
      expect(AudioPrefetch.manifestWarmer, equals(AudioStreamingProxy.warmManifest));
    });
  });

  group('prefetching a direct URL', () {
    test('warms the URL and nothing else', () async {
      await AudioPrefetch.warmResolved(
        const ResolvedAudioInfo(
          url: 'https://playback.example.com/track/playlist.m3u8',
          source: 'soundcloud_full',
        ),
        songId: 'song-2',
      );

      expect(urlWarms, ['https://playback.example.com/track/playlist.m3u8']);
      expect(manifestWarms, isEmpty);
    });

    test('the real warmer asks for a bounded range and stops at the cap',
        () async {
      AudioPrefetch.resetWarmers();

      const chunkSize = 8 * 1024;
      const totalBytes = 1024 * 1024;
      String? seenRange;
      var sentBytes = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        seenRange = request.headers.value('range');
        // A server that ignores the range header on purpose, in small chunks:
        // the client has to stop reading at the cap instead of taking the file.
        request.response.statusCode = 200;
        for (var sent = 0; sent < totalBytes; sent += chunkSize) {
          request.response.add(List<int>.filled(chunkSize, 0));
          sentBytes = sent + chunkSize;
          await request.response.flush();
        }
        await request.response.close();
      });

      final url = 'http://127.0.0.1:${server.port}/track.mp3';
      final read = await AudioPrefetch.urlWarmer(url);
      await server.close(force: true);

      // The request asks for a bounded range...
      expect(seenRange, 'bytes=0-${AudioPrefetch.warmBytes - 1}');
      // ...and the client stops reading at the cap, give or take the chunk that
      // crossed it, instead of consuming the whole file.
      expect(read, lessThanOrEqualTo(AudioPrefetch.warmBytes + chunkSize));
      expect(read, lessThan(totalBytes));
      expect(AudioPrefetch.warmBytes, lessThanOrEqualTo(48 * 1024));
      // For the record: a compliant server would have sent the range only.
      expect(sentBytes, lessThanOrEqualTo(totalBytes));
    });
  });

  test('a result with nothing playable warms nothing', () async {
    await AudioPrefetch.warmResolved(
      const ResolvedAudioInfo(url: '', source: 'innertube'),
      songId: 'song-3',
    );

    expect(manifestWarms, isEmpty);
    expect(urlWarms, isEmpty);
  });
}
