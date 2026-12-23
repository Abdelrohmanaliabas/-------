import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/utils/arabic_text.dart';
import '../../domain/models/song.dart';
import 'offline_store.dart';

/// One song found by matching words from its lyrics.
class LyricMatch {
  final String id;
  final String title;
  final String artist;
  final String? album;
  final Duration duration;
  final String? line;

  const LyricMatch({
    required this.id,
    required this.title,
    required this.artist,
    this.album,
    required this.duration,
    this.line,
  });

  Song toSong() {
    return Song(
      id: 'lyr_$id',
      title: title,
      artist: artist,
      album: album ?? '',
      artworkUrl: '',
      audioUrl: '',
      duration: duration,
      genre: '',
    );
  }
}

/// Lyrics lookup backed by LRCLIB (lrclib.net), a free community lyrics
/// database with a public JSON API and no key.
///
/// This is what makes "search by a line I remember" possible: the app asks for
/// the words, not the title. Nothing here invents a match from a title — a
/// result only appears if the query appears in the lyrics text returned by the
/// service. If LRCLIB has no lyrics for a track, that track cannot be found this
/// way, and the search screen says so rather than showing a title match dressed
/// up as a lyric match.
class LyricsService {
  LyricsService({
    http.Client? client,
    KeyValueStore? cacheStore,
    this.endpoint = 'https://lrclib.net/api',
    this.timeout = const Duration(seconds: 4),
  })  : _client = client ?? http.Client(),
        _cacheStore = cacheStore ?? const SharedPrefsKeyValueStore();

  static const String cacheKey = 'mazikty_lyrics_cache_v1';
  static const int _maxCachedQueries = 120;

  final http.Client _client;
  final KeyValueStore _cacheStore;
  final String endpoint;
  final Duration timeout;

  final Map<String, List<LyricMatch>> _memory = {};
  Map<String, List<LyricMatch>>? _persisted;
  Future<void> _queue = Future<void>.value();

  Future<Map<String, List<LyricMatch>>> _loadPersisted() async {
    final existing = _persisted;
    if (existing != null) return existing;
    final map = <String, List<LyricMatch>>{};
    try {
      final raw = await _cacheStore.getString(cacheKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          decoded.forEach((key, value) {
            if (value is List) {
              final matches = value
                  .whereType<Map<String, dynamic>>()
                  .map(decodeMatch)
                  .whereType<LyricMatch>()
                  .toList();
              if (matches.isNotEmpty) map[key] = matches;
            }
          });
        }
      }
    } catch (e) {
      debugPrint('Lyrics cache read error: $e');
    }
    return _persisted = map;
  }

  Future<void> _persistQuery(String key, List<LyricMatch> matches) async {
    final store = await _loadPersisted();
    store[key] = matches;
    if (store.length > _maxCachedQueries) {
      final oldest = store.keys.take(store.length - _maxCachedQueries).toList();
      for (final k in oldest) {
        store.remove(k);
      }
    }
    _queue = _queue.then((_) async {
      try {
        final payload = jsonEncode({
          for (final entry in store.entries)
            entry.key: entry.value.map(encodeMatch).toList(),
        });
        await _cacheStore.setString(cacheKey, payload);
      } catch (e) {
        debugPrint('Lyrics cache write error: $e');
      }
    });
    await _queue;
  }

  /// Cached matches for a query, or an empty list. Synchronous so the search
  /// field can show remembered lyric hits before any network call returns.
  List<LyricMatch> cachedSync(String query) {
    final key = ArabicText.normalize(query);
    if (key.isEmpty) return const [];
    return _memory[key] ?? _persisted?[key] ?? const [];
  }

  Future<void> warmUp() async {
    await _loadPersisted();
  }

  /// Searches lyrics text for [query]. Returns only songs whose lyrics actually
  /// contain the words typed.
  Future<List<LyricMatch>> search(String query) async {
    final raw = query.trim();
    if (raw.length < 3) return const [];
    final key = ArabicText.normalize(raw);
    if (key.isEmpty) return const [];

    final cached = _memory[key];
    if (cached != null) return cached;

    await _loadPersisted();
    final remembered = _persisted?[key];
    if (remembered != null && remembered.isNotEmpty) {
      _memory[key] = remembered;
      return remembered;
    }

    List<LyricMatch> matches = const [];
    try {
      final uri = Uri.parse('$endpoint/search?q=${Uri.encodeComponent(raw)}');
      final response = await _client
          .get(uri, headers: const {'User-Agent': 'Mazikty/1.0 (personal app)'})
          .timeout(timeout);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is List) {
          matches = _rank(
            decoded
                .whereType<Map<String, dynamic>>()
                .map((json) => parseMatch(json, query: raw))
                .whereType<LyricMatch>()
                .toList(),
            raw,
          );
        }
      }
    } catch (e) {
      debugPrint('Lyrics search failed for "$raw": $e');
      return const [];
    }

    _memory[key] = matches;
    await _persistQuery(key, matches);
    return matches;
  }

  /// Keeps only matches that really contain the query, best line first.
  List<LyricMatch> _rank(List<LyricMatch> candidates, String query) {
    final tokens = ArabicText.tokens(query);
    final scored = <MapEntry<LyricMatch, int>>[];
    for (final match in candidates) {
      if (match.line == null) continue;
      final line = ArabicText.normalize(match.line!);
      var hits = 0;
      for (final token in tokens) {
        if (line.contains(token)) hits++;
      }
      if (hits == 0) continue;
      if (match.duration.inSeconds < 45 || match.duration.inSeconds > 900) continue;
      scored.add(MapEntry(match, hits));
    }
    scored.sort((a, b) {
      final byHits = b.value.compareTo(a.value);
      if (byHits != 0) return byHits;
      return a.key.title.compareTo(b.key.title);
    });
    final seen = <String>{};
    final out = <LyricMatch>[];
    for (final entry in scored) {
      final dedupe = ArabicText.normalize('${entry.key.title}|${entry.key.artist}');
      if (!seen.add(dedupe)) continue;
      out.add(entry.key);
      if (out.length >= 10) break;
    }
    return out;
  }

  /// Parses one LRCLIB result. Exposed for tests.
  static LyricMatch? parseMatch(Map<String, dynamic> json, {String? query}) {
    final title = (json['trackName'] ?? json['title']) as String?;
    final artist = (json['artistName'] ?? json['artist']) as String?;
    if (title == null || title.isEmpty || artist == null || artist.isEmpty) {
      return null;
    }
    if (json['instrumental'] == true) return null;
    final id = json['id']?.toString() ??
        ArabicText.slug('$title|$artist');
    final seconds = (json['duration'] as num?)?.toInt() ?? 0;
    final lyrics = (json['plainLyrics'] as String?) ?? '';
    final line = firstMatchingLine(lyrics, query ?? '');
    return LyricMatch(
      id: id,
      title: title,
      artist: artist,
      album: json['albumName'] as String?,
      duration: Duration(seconds: seconds),
      line: line,
    );
  }

  /// First lyric line that contains any of the query tokens. Exposed for tests.
  static String? firstMatchingLine(String lyrics, String query) {
    if (lyrics.isEmpty || query.isEmpty) return null;
    final tokens = ArabicText.tokens(query);
    if (tokens.isEmpty) return null;
    final lines = lyrics.split(RegExp(r'\r?\n'));
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) continue;
      final normalized = ArabicText.normalize(trimmed);
      for (final token in tokens) {
        if (token.length >= 3 && normalized.contains(token)) return trimmed;
      }
    }
    return null;
  }

  static Map<String, dynamic> encodeMatch(LyricMatch match) => {
        'id': match.id,
        'title': match.title,
        'artist': match.artist,
        'album': match.album,
        'duration': match.duration.inSeconds,
        'line': match.line,
      };

  static LyricMatch? decodeMatch(Map<String, dynamic> json) {
    final title = json['title'] as String?;
    final artist = json['artist'] as String?;
    if (title == null || artist == null) return null;
    return LyricMatch(
      id: json['id'] as String? ?? ArabicText.slug('$title|$artist'),
      title: title,
      artist: artist,
      album: json['album'] as String?,
      duration: Duration(seconds: (json['duration'] as num?)?.toInt() ?? 0),
      line: json['line'] as String?,
    );
  }
}
