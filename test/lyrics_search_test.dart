import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mazikty/data/services/lyrics_service.dart';
import 'package:mazikty/data/services/offline_store.dart';

void main() {
  const body = '''
  [
    {"id": 1, "trackName": "تملي معاك", "artistName": "عمرو دياب", "albumName": "تملي معاك",
     "duration": 240, "instrumental": false,
     "plainLyrics": "تملي معاك\\nو لو بعيد عني\\nهفضل أقولك"},
    {"id": 2, "trackName": "أغنية أخرى", "artistName": "فنان", "albumName": "",
     "duration": 200, "instrumental": false,
     "plainLyrics": "كلمات لا علاقة لها بالبحث"},
    {"id": 3, "trackName": "مقطوعة", "artistName": "عازف", "albumName": "",
     "duration": 100, "instrumental": true, "plainLyrics": null}
  ]
  ''';

  test('finds a song from a line of its lyrics and quotes that line', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/search');
      return http.Response(body, 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });
    final service = LyricsService(client: client, cacheStore: MemoryKeyValueStore());

    final matches = await service.search('هفضل أقولك');
    expect(matches.length, 1);
    expect(matches.first.title, 'تملي معاك');
    expect(matches.first.artist, 'عمرو دياب');
    expect(matches.first.line, contains('هفضل'));
    expect(matches.first.toSong().id, 'lyr_1');
  });

  test('does not return a song just because the title is similar', () async {
    final client = MockClient((request) async =>
        http.Response(body, 200, headers: {'content-type': 'application/json; charset=utf-8'}));
    final service = LyricsService(client: client, cacheStore: MemoryKeyValueStore());

    final matches = await service.search('كلمات لا علاقة');
    // The query is in the lyrics of "أغنية أخرى", so that one is a real hit and
    // the instrumental and the unrelated track are not.
    expect(matches.map((m) => m.id), ['2']);
  });

  test('a query that appears nowhere in any lyrics returns nothing', () async {
    final client = MockClient((request) async =>
        http.Response(body, 200, headers: {'content-type': 'application/json; charset=utf-8'}));
    final service = LyricsService(client: client, cacheStore: MemoryKeyValueStore());
    expect(await service.search('ززززززز'), isEmpty);
  });

  test('results are cached and served without a second request', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return http.Response(body, 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });
    final kv = MemoryKeyValueStore();
    final first = LyricsService(client: client, cacheStore: kv);
    await first.search('هفضل أقولك');
    expect(calls, 1);

    final second = LyricsService(client: client, cacheStore: kv);
    final again = await second.search('هفضل أقولك');
    expect(again.isNotEmpty, isTrue);
    expect(calls, 1, reason: 'the cached answer should not hit the network again');
  });

  test('a network failure is a miss, not an exception', () async {
    final client = MockClient((request) async => throw const SocketExceptionStub());
    final service = LyricsService(client: client, cacheStore: MemoryKeyValueStore());
    expect(await service.search('أي كلام'), isEmpty);
  });

  test('firstMatchingLine skips the timestamp headers', () {
    final line = LyricsService.firstMatchingLine('[00:12] كلام أول\nهفضل أقولك دايماً', 'هفضل');
    expect(line, 'هفضل أقولك دايماً');
  });

  test('encoded matches round-trip through the cache format', () {
    const match = LyricMatch(
      id: '9',
      title: 'عنوان',
      artist: 'فنان',
      duration: Duration(seconds: 120),
      line: 'سطر',
    );
    final decoded = LyricsService.decodeMatch(LyricsService.encodeMatch(match));
    expect(decoded!.title, 'عنوان');
    expect(decoded.duration.inSeconds, 120);
    expect(decoded.line, 'سطر');
  });
}

class SocketExceptionStub implements Exception {
  const SocketExceptionStub();
  @override
  String toString() => 'socket closed';
}
