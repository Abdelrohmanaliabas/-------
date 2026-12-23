import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/media_item_factory.dart';
import 'package:mazikty/domain/models/song.dart';

Song _song({
  String id = 'yt_abc',
  String artworkUrl = 'https://cdn.example/cover.jpg',
  Duration duration = const Duration(minutes: 4),
}) =>
    Song(
      id: id,
      title: 'وسع وسع',
      artist: 'أحمد سعد',
      album: 'فيلم عهم',
      artworkUrl: artworkUrl,
      audioUrl: '',
      duration: duration,
      genre: 'بوب عربي',
    );

void main() {
  test('the notification gets the track it is actually playing', () {
    final item = MediaItemFactory.forSong(_song());
    expect(item.id, 'yt_abc');
    expect(item.title, 'وسع وسع');
    expect(item.artist, 'أحمد سعد');
    expect(item.album, 'فيلم عهم');
    expect(item.duration, const Duration(minutes: 4));
    expect(item.artUri.toString(), 'https://cdn.example/cover.jpg');
  });

  test('a blank artwork url becomes no artwork, not an empty uri', () {
    final item = MediaItemFactory.forSong(_song(artworkUrl: ''));
    expect(item.artUri, isNull);
  });

  test('a saved cover beats the network one', () {
    final item = MediaItemFactory.forSong(
      _song(),
      localArtworkPath: '/data/mazikty_offline/art/yt_abc.jpg',
    );
    expect(item.artUri!.scheme, 'file');
    expect(item.artUri!.path, '/data/mazikty_offline/art/yt_abc.jpg');
  });

  test('an id is never empty even for a song built without one', () {
    final item = MediaItemFactory.forSong(_song(id: '  '));
    expect(item.id.trim().isNotEmpty, isTrue);
    expect(item.id, 'وسع وسع|أحمد سعد');
  });

  test('a zero duration is left unset so the system does not show 0:00', () {
    final item = MediaItemFactory.forSong(_song(duration: Duration.zero));
    expect(item.duration, isNull);
  });
}
