import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/playlist_catalog_service.dart';

void main() {
  test('a mood word is expanded into queries a catalogue indexes', () {
    final queries = PlaylistCatalogService.expandQuery('جيم');
    expect(queries.first, 'جيم');
    expect(queries.any((q) => q.contains('gym')), isTrue);
  });

  test('an ordinary query is not expanded', () {
    expect(PlaylistCatalogService.expandQuery('عمرو دياب'), ['عمرو دياب']);
  });

  test('maps a Deezer playlist result and keeps its id namespace', () {
    final playlist = PlaylistCatalogService.mapPlaylist({
      'id': 908622995,
      'title': 'Gym Motivation',
      'picture_big': 'https://cdn/x.jpg',
      'nb_tracks': 42,
    });
    expect(playlist, isNotNull);
    expect(playlist!.id, 'deezer_pl_908622995');
    expect(playlist.songs, isEmpty);
    expect(playlist.isCustom, isFalse);
    expect(playlist.description, contains('42'));
  });

  test('maps a Deezer track without using the 30 second preview', () {
    final song = PlaylistCatalogService.mapTrack({
      'id': 3135556,
      'title': 'Harder Better',
      'duration': 224,
      'preview': 'https://cdnt-preview/x.mp3',
      'artist': {'name': 'Daft Punk'},
      'album': {'title': 'Discovery', 'cover_big': 'https://cdn/c.jpg'},
    });
    expect(song, isNotNull);
    expect(song!.id, 'dz_3135556');
    expect(song.audioUrl, isEmpty);
    expect(song.artist, 'Daft Punk');
    expect(song.duration.inSeconds, 224);
  });

  test('a malformed row is skipped instead of throwing', () {
    expect(PlaylistCatalogService.mapTrack({'id': 1}), isNull);
    expect(PlaylistCatalogService.mapPlaylist({'title': ''}), isNull);
  });
}
