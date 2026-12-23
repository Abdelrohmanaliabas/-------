import '../../core/utils/arabic_text.dart';
import '../../domain/models/song.dart';

/// What the app can actually know about taste without an audio fingerprinting
/// service: who made the track, what family of music it belongs to, what he
/// finished listening to, and what he plays next to what.
class MoodSignals {
  final Map<String, int> completedByArtist;
  final Map<String, int> startedByArtist;
  final List<Song> recent;
  final Set<String> favoriteIds;
  final Map<String, int> coPlay;

  const MoodSignals({
    this.completedByArtist = const {},
    this.startedByArtist = const {},
    this.recent = const [],
    this.favoriteIds = const {},
    this.coPlay = const {},
  });

  static const MoodSignals empty = MoodSignals();

  /// Builds signals from the listening history the app already keeps.
  /// [completed] and [recent] are most-recent-first.
  factory MoodSignals.fromHistory({
    required List<Song> completed,
    required List<Song> recent,
    required Set<String> favoriteIds,
  }) {
    final completedByArtist = <String, int>{};
    final startedByArtist = <String, int>{};
    for (final song in completed) {
      final key = ArabicText.normalize(song.artist);
      if (key.isEmpty) continue;
      completedByArtist[key] = (completedByArtist[key] ?? 0) + 1;
    }
    for (final song in recent) {
      final key = ArabicText.normalize(song.artist);
      if (key.isEmpty) continue;
      startedByArtist[key] = (startedByArtist[key] ?? 0) + 1;
    }
    final coPlay = <String, int>{};
    for (var i = 0; i + 1 < recent.length; i++) {
      final a = ArabicText.normalize(recent[i].title);
      final b = ArabicText.normalize(recent[i + 1].title);
      if (a.isEmpty || b.isEmpty) continue;
      final key = '$a|$b';
      coPlay[key] = (coPlay[key] ?? 0) + 1;
    }
    return MoodSignals(
      completedByArtist: completedByArtist,
      startedByArtist: startedByArtist,
      recent: recent,
      favoriteIds: favoriteIds,
      coPlay: coPlay,
    );
  }
}

/// Picks the next track so the vibe continues instead of jumping.
///
/// The ranking is deliberately explainable. Each candidate gets points for:
///   * same artist (+3.0) - the strongest honest signal the app has;
///   * same maqam (+2.0) or same genre (+1.2);
///   * artists he actually finishes songs from (+0.5 per completed song, max 2.0);
///   * tracks that have followed the seed before in his own history (+1.5);
///   * favourites (+0.6);
///   * minus 3.6 if it played in the last five tracks - more than the same-artist
///     bonus, so an immediate repeat never wins while anything else is left.
/// Nothing here claims acoustic similarity: there is no audio analysis in this
/// app, so "same mood" means same family of music plus his own behaviour.
class MoodEngine {
  const MoodEngine();

  static const double sameArtist = 3.0;
  static const double sameMaqam = 2.0;
  static const double sameGenre = 1.2;
  static const double coPlayBonus = 1.5;
  static const double favouriteBonus = 0.6;
  static const double recentPenalty = 3.6;
  static const int recentWindow = 5;

  /// The maqam a track belongs to, read from its genre tag ("مقام الكرد").
  static String maqamOf(Song song) {
    final genre = ArabicText.normalize(song.genre);
    if (!genre.contains('مقام')) return '';
    return genre;
  }

  static double artistAffinity(String artist, MoodSignals signals) {
    final key = ArabicText.normalize(artist);
    if (key.isEmpty) return 0;
    final completed = signals.completedByArtist[key] ?? 0;
    final started = signals.startedByArtist[key] ?? 0;
    final raw = completed * 0.5 + started * 0.1;
    return raw > 2.0 ? 2.0 : raw;
  }

  double score(Song candidate, Song seed, MoodSignals signals) {
    var total = 0.0;
    final candidateArtist = ArabicText.normalize(candidate.artist);
    final seedArtist = ArabicText.normalize(seed.artist);
    if (candidateArtist.isNotEmpty && candidateArtist == seedArtist) {
      total += sameArtist;
    }
    final candidateMaqam = maqamOf(candidate);
    final seedMaqam = maqamOf(seed);
    if (seedMaqam.isNotEmpty && candidateMaqam == seedMaqam) {
      total += sameMaqam;
    } else if (ArabicText.normalize(candidate.genre) == ArabicText.normalize(seed.genre) &&
        seed.genre.trim().isNotEmpty) {
      total += sameGenre;
    }
    total += artistAffinity(candidate.artist, signals);
    final pairKey =
        '${ArabicText.normalize(seed.title)}|${ArabicText.normalize(candidate.title)}';
    final coPlay = signals.coPlay[pairKey] ?? 0;
    if (coPlay > 0) total += coPlayBonus * (coPlay > 2 ? 2 : 1);
    if (signals.favoriteIds.contains(candidate.id)) total += favouriteBonus;
    final recentIds = signals.recent.take(recentWindow).map((s) => s.id).toSet();
    if (recentIds.contains(candidate.id)) total -= recentPenalty;
    return total;
  }

  /// Ranked candidates, best first. The seed itself and duplicates are removed.
  List<Song> rank({
    required Song seed,
    required Iterable<Song> pool,
    MoodSignals signals = MoodSignals.empty,
    int limit = 15,
  }) {
    final seen = <String>{seed.id};
    final scored = <MapEntry<Song, double>>[];
    for (final candidate in pool) {
      if (!seen.add(candidate.id)) continue;
      final titleKey = ArabicText.normalize('${candidate.title}|${candidate.artist}');
      if (titleKey == ArabicText.normalize('${seed.title}|${seed.artist}')) continue;
      scored.add(MapEntry(candidate, score(candidate, seed, signals)));
    }
    scored.sort((a, b) {
      final byScore = b.value.compareTo(a.value);
      if (byScore != 0) return byScore;
      // Stable tie-break so the same queue does not reorder between rebuilds.
      return a.key.id.compareTo(b.key.id);
    });
    return scored.take(limit).map((e) => e.key).toList();
  }
}
