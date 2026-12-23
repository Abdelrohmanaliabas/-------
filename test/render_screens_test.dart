// Renders the main screens at his phone's size with the real bundled Cairo font,
// so a design change can be looked at instead of described.
//
// Run with:  flutter test test/render_screens_test.dart --update-goldens
// Output:    test/renders/<screen>_<size>.png
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/core/constants/app_theme.dart';
import 'package:mazikty/data/mock/sample_music_data.dart';
import 'package:mazikty/data/services/offline_store.dart';
import 'package:mazikty/data/services/download_service.dart';
import 'package:mazikty/domain/models/album.dart';
import 'package:mazikty/domain/models/artist.dart';
import 'package:mazikty/domain/models/genre.dart';
import 'package:mazikty/domain/models/playlist.dart';
import 'package:mazikty/domain/models/song.dart';
import 'package:mazikty/data/services/music_api_service.dart';
import 'package:mazikty/presentation/providers/service_providers.dart';
import 'package:mazikty/presentation/screens/downloads/downloads_screen.dart';
import 'package:mazikty/presentation/screens/favorites/favorites_screen.dart';
import 'package:mazikty/presentation/screens/home/home_screen.dart';
import 'package:mazikty/presentation/screens/library/library_screen.dart';
import 'package:mazikty/presentation/screens/player/player_view.dart';
import 'package:mazikty/presentation/providers/audio_player_provider.dart';
import 'package:mazikty/presentation/screens/search/search_screen.dart';
import 'package:mazikty/presentation/providers/search_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Serves the curated catalogue instead of the network, so a render shows the
/// real layout rather than a loading spinner or an error state.
class _LocalApi implements MusicApiService {
  @override
  Future<List<Song>> fetchPopularSongs() async => SampleMusicData.songs;
  @override
  Future<List<Song>> fetchRecommendedSongs() async => SampleMusicData.songs.reversed.toList();
  @override
  Future<List<Song>> fetchNewReleases() async => SampleMusicData.songs.take(6).toList();
  @override
  Future<List<Song>> fetchRecentlyPlayed() async => SampleMusicData.songs.take(4).toList();
  @override
  Future<List<Song>> fetchContinueListening() async => SampleMusicData.songs.take(3).toList();
  @override
  Future<List<Genre>> fetchGenres() async => SampleMusicData.genres;
  @override
  Future<List<Artist>> fetchFeaturedArtists() async => SampleMusicData.artists;
  @override
  Future<List<Playlist>> fetchFeaturedPlaylists() async => SampleMusicData.curatedPlaylists;
  @override
  Future<List<Song>> searchSongs(String query) async => SampleMusicData.songs;
  @override
  Future<List<Artist>> searchArtists(String query) async => SampleMusicData.artists.take(3).toList();
  @override
  Future<List<Album>> searchAlbums(String query) async => SampleMusicData.albums.take(3).toList();
  @override
  Future<List<Playlist>> searchPlaylists(String query) async =>
      SampleMusicData.curatedPlaylists.take(4).toList();
  @override
  Future<Song?> getSongById(String id) async =>
      SampleMusicData.songs.where((s) => s.id == id).firstOrNull;
  @override
  Future<Artist?> getArtistById(String id) async =>
      SampleMusicData.artists.where((a) => a.id == id).firstOrNull;
  @override
  Future<List<Song>> getSongsByArtist(String artistId) async =>
      SampleMusicData.songs.where((s) => s.artistId == artistId).toList();
  @override
  Future<Album?> getAlbumById(String id) async =>
      SampleMusicData.albums.where((a) => a.id == id).firstOrNull;
  @override
  Future<List<Song>> getSongsByAlbum(String albumId) async =>
      SampleMusicData.songs.where((s) => s.albumId == albumId).toList();
  @override
  Future<List<Song>> getSongsByGenre(String genreId) async => SampleMusicData.songs;
  @override
  Future<List<Song>> getRelatedSongs(Song song) async =>
      SampleMusicData.songs.where((s) => s.id != song.id).take(10).toList();
}

Future<OfflineStore> _libraryWithSongs() async {
  final dir = await Directory.systemTemp.createTemp('mazikty_render_lib');
  final store = OfflineStore(
    keyValueStore: MemoryKeyValueStore(),
    directoryProvider: () async => dir,
    downloader: (song, target, {onProgress}) async {
      target.writeAsBytesSync(List<int>.filled(60 * 1024, 1));
      return const Duration(minutes: 3);
    },
  );
  for (final song in SampleMusicData.songs.take(4)) {
    await store.save(song, source: 'youtube', pinned: song == SampleMusicData.songs.first);
  }
  return store;
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size logical = const Size(360, 800),
  double textScale = 1.0,
}) async {
  tester.view.devicePixelRatio = 3.0;
  tester.view.physicalSize = Size(logical.width * 3, logical.height * 3);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final media = MediaQueryData(
    size: logical,
    devicePixelRatio: 3.0,
    textScaler: TextScaler.linear(textScale),
  );

  await tester.pumpWidget(
    MediaQuery(
      data: media,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: child,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

Widget _app(Widget screen, {required List<Override> overrides}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      locale: const Locale('ar', 'EG'),
      supportedLocales: const [Locale('ar', 'EG'), Locale('ar', ''), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child ?? const SizedBox.shrink()),
      home: screen,
    ),
  );
}

/// flutter_test does not register the app's bundled fonts on its own, so the
/// real Cairo faces are loaded here. Without this every Arabic glyph renders as
/// a box and the render tells you nothing about typography.
Future<void> _loadIcons() async {
  final data = await rootBundle.load('fonts/MaterialIcons-Regular.otf');
  final loader = FontLoader('MaterialIcons')..addFont(Future.value(data));
  await loader.load();
}

Future<void> _loadCairo() async {
  for (final weight in const ['Regular', 'SemiBold', 'Bold', 'Black']) {
    final data = await rootBundle.load('assets/fonts/Cairo-$weight.ttf');
    final loader = FontLoader('Cairo')..addFont(Future.value(data));
    await loader.load();
  }
}

/// Rasterising needs the real event loop, so it runs inside runAsync.
Future<void> _writePng(WidgetTester tester, GlobalKey key, String name) async {
  final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final directory = Directory('test/renders');
    if (!directory.existsSync()) directory.createSync(recursive: true);
    File('${directory.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late OfflineStore library;
  late List<Override> overrides;

  setUpAll(() async {
    await _loadCairo();
    await _loadIcons();
    SharedPreferences.setMockInitialValues({});
    // cached_network_image asks the platform for a cache directory; there is no
    // plugin host in a test, so answer it here.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.createTempSync('mz_cache').path,
    );
    library = await _libraryWithSongs();
    overrides = [
      musicApiServiceProvider.overrideWithValue(_LocalApi()),
      downloadServiceProvider.overrideWithValue(DownloadService(store: library)),
    ];
  });

  /// Renders the widget and writes the PNG itself. A golden comparison would
  /// fail on any machine that has not run --update-goldens first, and the
  /// renders are evidence for a person to look at, not a pixel regression test.
  Future<void> shot(
    WidgetTester tester,
    String name,
    Widget screen, {
    Size logical = const Size(360, 800),
    double textScale = 1.0,
  }) async {
    final key = GlobalKey();
    await _pump(
      tester,
      RepaintBoundary(key: key, child: _app(screen, overrides: overrides)),
      logical: logical,
      textScale: textScale,
    );
    await tester.pump(const Duration(milliseconds: 120));
    await _writePng(
      tester,
      key,
      '${name}_${logical.width.toInt()}x${logical.height.toInt()}'
      '${textScale == 1.0 ? '' : '_text${textScale.toStringAsFixed(1)}'}',
    );
  }

  testWidgets('home', (tester) async {
    await shot(tester, 'home', const HomeScreen());
  });

  testWidgets('library', (tester) async {
    await shot(tester, 'library', const LibraryScreen());
  });

  testWidgets('offline library', (tester) async {
    await shot(tester, 'downloads', const DownloadsScreen());
  });

  testWidgets('favorites', (tester) async {
    await shot(tester, 'favorites', const FavoritesScreen());
  });

  testWidgets('search', (tester) async {
    final container = ProviderContainer(overrides: overrides);
    container.read(searchQueryProvider.notifier).state = 'عمرو دياب';
    addTearDown(container.dispose);
    final key = GlobalKey();
    await _pump(
      tester,
      RepaintBoundary(
        key: key,
        child: UncontrolledProviderScope(
          container: container,
          child: _app(const SearchScreen(), overrides: const []),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await _writePng(tester, key, 'search_360x800');
  });

  testWidgets('player', (tester) async {
    final song = SampleMusicData.songs.first;
    final state = PlayerStateData(
      currentSong: song,
      isPlaying: true,
      position: const Duration(seconds: 71),
      duration: const Duration(minutes: 4, seconds: 12),
      queue: SampleMusicData.songs.take(6).toList(),
      currentIndex: 0,
    );
    final view = PlayerView(
      state: state,
      song: song,
      isFavorite: true,
      isDownloaded: false,
      isVideoMode: false,
      isLiked: false,
      isDisliked: false,
      onClose: () {},
      onToggleMode: (_) {},
      onMenu: () {},
      onLike: () {},
      onDislike: () {},
      onComments: () {},
      onSave: () {},
      onDownload: () {},
      onQueue: () {},
      onShuffle: () {},
      onPrevious: () {},
      onPlayPause: () {},
      onNext: () {},
      onRepeat: () {},
      onSeek: (_) {},
      onDragChanged: (_) {},
    );
    await shot(tester, 'player', view);
  });

  testWidgets('overflow check at 360x800 and 1.3x text scale', (tester) async {
    for (final scale in <double>[1.0, 1.3]) {
      for (final entry in <String, Widget>{
        'home': const HomeScreen(),
        'library': const LibraryScreen(),
        'downloads': const DownloadsScreen(),
        'favorites': const FavoritesScreen(),
        'search': const SearchScreen(),
      }.entries) {
        await _pump(tester, _app(entry.value, overrides: overrides), textScale: scale);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.takeException(),
          isNull,
          reason: '${entry.key} threw at text scale $scale',
        );
      }
    }
  });
}
