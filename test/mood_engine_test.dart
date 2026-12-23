import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/mood_engine.dart';
import 'package:mazikty/domain/models/song.dart';

Song _song(String id, String artist, {String genre = 'بوب عربي', String title = ''}) => Song(
      id: id,
      title: title.isEmpty ? 'أغنية $id' : title,
      artist: artist,
      album: '',
      artworkUrl: '',
      audioUrl: '',
      duration: const Duration(minutes: 3),
      genre: genre,
    );

void main() {
  const engine = MoodEngine();
  final seed = _song('seed', 'عمرو دياب', genre: 'مقام الكرد', title: 'تملي معاك');

  test('same artist wins over an unrelated track', () {
    final ranked = engine.rank(
      seed: seed,
      pool: [
        _song('same_artist', 'عمرو دياب'),
        _song('other', 'ويجز', genre: 'راب'),
        _song('same_genre', 'شيرين', genre: 'مقام الكرد'),
      ],
      limit: 3,
    );
    expect(ranked.first.id, 'same_artist');
  });

  test('same maqam beats a plain unrelated genre', () {
    final ranked = engine.rank(
      seed: seed,
      pool: [
        _song('plain', 'مطرب آخر', genre: 'راب'),
        _song('maqam', 'مطرب آخر', genre: 'مقام الكرد'),
      ],
      limit: 2,
    );
    expect(ranked.first.id, 'maqam');
  });

  test('an artist he finishes songs from is preferred', () {
    final signals = MoodSignals.fromHistory(
      completed: [_song('x', 'محمد حماقي'), _song('y', 'محمد حماقي')],
      recent: const [],
      favoriteIds: const {},
    );
    final ranked = engine.rank(
      seed: seed,
      pool: [_song('nobody', 'غير معروف'), _song('hamaki', 'محمد حماقي')],
      signals: signals,
      limit: 2,
    );
    expect(ranked.first.id, 'hamaki');
  });

  test('the seed is never returned and nothing repeats inside the queue', () {
    final ranked = engine.rank(
      seed: seed,
      pool: [seed, _song('a', 'عمرو دياب'), _song('a', 'عمرو دياب')],
      limit: 10,
    );
    expect(ranked.any((s) => s.id == 'seed'), isFalse);
    expect(ranked.where((s) => s.id == 'a').length, 1);
  });

  test('a track played moments ago is pushed down', () {
    final signals = MoodSignals.fromHistory(
      completed: const [],
      recent: [_song('just_played', 'عمرو دياب')],
      favoriteIds: const {},
    );
    final ranked = engine.rank(
      seed: seed,
      pool: [_song('just_played', 'عمرو دياب'), _song('fresh', 'شيرين')],
      signals: signals,
      limit: 2,
    );
    expect(ranked.first.id, 'fresh');
  });

  test('ordering is stable for identical scores', () {
    final a = engine.rank(seed: seed, pool: [_song('b', 'x'), _song('a', 'x')], limit: 2);
    final b = engine.rank(seed: seed, pool: [_song('b', 'x'), _song('a', 'x')], limit: 2);
    expect(a.map((s) => s.id).toList(), b.map((s) => s.id).toList());
  });
}
