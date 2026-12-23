import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/utils/arabic_text.dart';
import '../../domain/models/playlist.dart';
import '../../domain/models/song.dart';

/// Whole-playlist search and playlist loading.
///
/// Deezer's public catalogue is the source: `/search/playlist` for discovery and
/// `/playlist/{id}/tracks` for the contents. A playlist result used to arrive
/// with no songs at all, so tapping it showed an empty list; [fetchPlaylistSongs]
/// is what makes "gym playlist" actually playable.
class PlaylistCatalogService {
  PlaylistCatalogService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const String deezerPrefix = 'deezer_pl_';
  static const String _fallbackArt =
      'https://cdn-images.dzcdn.net/images/cover/55cb6633ae9b1a4dfa168b72707747d7/500x500-000000-80-0-0.jpg';

  /// Mood and theme words, Arabic to the queries that actually return playlists.
  /// "جيم" is not a Deezer tag; "gym workout" is.
  static const Map<String, List<String>> moodExpansions = {
    'جيم': ['gym workout', 'workout motivation', 'طاقة وحيوية'],
    'رياضه': ['gym workout', 'running playlist'],
    'رياضة': ['gym workout', 'running playlist'],
    'مود': ['mood', 'مزاج', 'late night'],
    'هاديه': ['chill', 'relaxing', 'هادئ'],
    'هادية': ['chill', 'relaxing', 'هادئ'],
    'هدوء': ['chill', 'relaxing'],
    'رومانسي': ['romantic arabic', 'رومانسي'],
    'رومانسية': ['romantic arabic', 'رومانسي'],
    'حزين': ['sad arabic', 'حزين'],
    'طرب': ['tarab', 'طرب كلاسيك'],
    'حماس': ['hype', 'energy', 'حماس'],
    'سفر': ['road trip', 'travel'],
    'مذاكره': ['study', 'focus', 'مذاكرة'],
    'مذاكرة': ['study', 'focus', 'مذاكرة'],
    'نوم': ['sleep', 'نوم'],
    'عيد': ['eid', 'عيد'],
    'رمضان': ['ramadan', 'رمضان'],
  };

  /// Queries to run for a mood word: the word itself plus its expansions.
  static List<String> expandQuery(String query) {
    final normalized = ArabicText.normalize(query);
    final out = <String>{query.trim()};
    if (normalized.isEmpty) return out.toList();
    for (final entry in moodExpansions.entries) {
      final key = ArabicText.normalize(entry.key);
      if (key == normalized || normalized.contains(key)) {
        out.addAll(entry.value);
      }
    }
    return out.where((q) => q.trim().isNotEmpty).take(3).toList();
  }

  Future<List<Playlist>> searchPlaylists(String query, {int limit = 20}) async {
    final queries = expandQuery(query);
    final results = await Future.wait(
      queries.map((q) => _searchOnce(q).catchError((_) => <Playlist>[])),
    );
    final seen = <String>{};
    final merged = <Playlist>[];
    for (final list in results) {
      for (final playlist in list) {
        final key = ArabicText.normalize(playlist.name);
        if (!seen.add(key)) continue;
        merged.add(playlist);
        if (merged.length >= limit) return merged;
      }
    }
    return merged;
  }

  Future<List<Playlist>> _searchOnce(String query) async {
    final uri = Uri.parse(
        'https://api.deezer.com/search/playlist?q=${Uri.encodeComponent(query)}&limit=15');
    final response = await _client.get(uri).timeout(const Duration(seconds: 4));
    if (response.statusCode != 200) return const [];
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) return const [];
    final data = decoded['data'];
    if (data is! List) return const [];
    return data
        .whereType<Map<String, dynamic>>()
        .map(mapPlaylist)
        .whereType<Playlist>()
        .toList();
  }

  /// Songs inside a playlist. Empty list when the id is not ours or the call
  /// fails, so the caller can fall back to an empty state instead of hanging.
  Future<List<Song>> fetchPlaylistSongs(String playlistId) async {
    if (!playlistId.startsWith(deezerPrefix)) return const [];
    final id = playlistId.substring(deezerPrefix.length);
    try {
      final uri = Uri.parse('https://api.deezer.com/playlist/$id/tracks?limit=100');
      final response = await _client.get(uri).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) return const [];
      final data = decoded['data'];
      if (data is! List) return const [];
      final songs = <Song>[];
      final seen = <String>{};
      for (final item in data.whereType<Map<String, dynamic>>()) {
        final song = mapTrack(item);
        if (song == null) continue;
        if (!seen.add(song.id)) continue;
        songs.add(song);
      }
      return songs;
    } catch (e) {
      debugPrint('Playlist fetch failed for $playlistId: $e');
      return const [];
    }
  }

  /// Maps one Deezer playlist search result. Exposed for tests.
  static Playlist? mapPlaylist(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'] as String?;
    if (id == null || title == null || title.isEmpty) return null;
    final tracks = (json['nb_tracks'] as num?)?.toInt() ?? 0;
    return Playlist(
      id: '$deezerPrefix$id',
      name: title,
      artworkUrl: (json['picture_big'] as String?) ??
          (json['picture_medium'] as String?) ??
          _fallbackArt,
      description: 'قائمة تشغيل ديزر · $tracks مقطع',
      songs: const [],
      isCustom: false,
    );
  }

  /// Maps one Deezer track. The 30-second preview Deezer hands out anonymously is
  /// deliberately not used as the audio source: playback resolves the full track
  /// by title and artist, the same way every other result in this app plays.
  static Song? mapTrack(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'] as String?;
    final artist = json['artist'];
    if (id == null || title == null || title.isEmpty) return null;
    final artistName = artist is Map<String, dynamic>
        ? (artist['name'] as String? ?? '')
        : (artist as String? ?? '');
    final album = json['album'];
    final albumTitle =
        album is Map<String, dynamic> ? (album['title'] as String? ?? '') : '';
    final artwork = album is Map<String, dynamic>
        ? (album['cover_big'] as String? ?? album['cover_medium'] as String? ?? '')
        : '';
    final seconds = (json['duration'] as num?)?.toInt() ?? 0;
    return Song(
      id: 'dz_$id',
      title: title,
      artist: artistName,
      album: albumTitle,
      artworkUrl: artwork.isEmpty ? _fallbackArt : artwork,
      audioUrl: '',
      duration: Duration(seconds: seconds),
      genre: '',
    );
  }
}
