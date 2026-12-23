/// Arabic-aware text normalisation shared by search, lyrics lookup and the
/// offline library.
///
/// Search in this app has to work for the way Arabic is actually typed:
/// with or without tashkeel, with alef/hamza variants, with ta marbuta or ha,
/// and with or without the definite article. Everything that indexes or
/// compares user text goes through [normalize] so two spellings of the same
/// word meet in the same place.
class ArabicText {
  ArabicText._();

  static final RegExp _tashkeel = RegExp(r'[\u064B-\u065F\u0670\u0640]');
  static final RegExp _tatweel = RegExp(r'\u0640');
  static final RegExp _nonWord = RegExp(r'[^\w\s\u0600-\u06FF]+');
  static final RegExp _spaces = RegExp(r'\s+');

  static const Map<String, String> _letterMap = {
    'أ': 'ا', 'إ': 'ا', 'آ': 'ا', 'ٱ': 'ا',
    'ة': 'ه',
    'ى': 'ي',
    'ؤ': 'و',
    'ئ': 'ي',
  };

  /// Lowercases, strips tashkeel and tatweel, folds alef/ya/ta-marbuta variants
  /// and collapses whitespace. Punctuation becomes a space so "بنت-الجيران"
  /// and "بنت الجيران" match.
  static String normalize(String input) {
    if (input.isEmpty) return '';
    var out = input.replaceAll(_tashkeel, '').replaceAll(_tatweel, '');
    final buffer = StringBuffer();
    for (final rune in out.runes) {
      final ch = String.fromCharCode(rune);
      buffer.write(_letterMap[ch] ?? ch);
    }
    out = buffer.toString().toLowerCase();
    out = out.replaceAll(_nonWord, ' ');
    return out.replaceAll(_spaces, ' ').trim();
  }

  /// Normalised word tokens, in order, with duplicates kept.
  static List<String> tokens(String input) {
    final n = normalize(input);
    if (n.isEmpty) return const [];
    return n.split(' ').where((t) => t.isNotEmpty).toList();
  }

  /// True when every token of [query] appears somewhere in [haystack]'s
  /// normalised text. Used so "حماقي بنت" finds "بنت الجيران - محمد حماقي".
  static bool containsAllTokens(String haystack, String query) {
    final h = normalize(haystack);
    if (h.isEmpty) return false;
    final q = tokens(query);
    if (q.isEmpty) return false;
    for (final token in q) {
      if (!h.contains(token)) return false;
    }
    return true;
  }

  /// Same as [containsAllTokens] but also accepts the query with its Arabic
  /// definite article removed ("الغزالة" -> "غزاله" matches "غزاله").
  static bool looselyContains(String haystack, String query) {
    if (containsAllTokens(haystack, query)) return true;
    final q = tokens(query);
    if (q.isEmpty) return false;
    final stripped = q.map((t) => (t.startsWith('ال') && t.length > 3) ? t.substring(2) : t);
    final h = normalize(haystack);
    for (final token in stripped) {
      if (!h.contains(token)) return false;
    }
    return true;
  }

  /// A stable, filesystem-safe key for a song id or a text value.
  static String slug(String input) {
    final n = normalize(input).replaceAll(' ', '_');
    final safe = n.replaceAll(RegExp(r'[^a-z0-9_\u0600-\u06FF]'), '');
    if (safe.isEmpty) {
      return input.codeUnits.fold<int>(17, (a, b) => (a * 31 + b) & 0x7fffffff).toRadixString(16);
    }
    if (safe.length <= 80) return safe;
    return safe.substring(0, 80);
  }
}
