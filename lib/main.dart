import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:window_manager/window_manager.dart';
import 'core/constants/app_theme.dart';
import 'presentation/screens/main_scaffold_screen.dart';

class MaziktyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback = (X509Certificate cert, String host, int port) => true;
  }
}

void main() async {
  HttpOverrides.global = MaziktyHttpOverrides();
  WidgetsFlutterBinding.ensureInitialized();

  // Set immersive dark status & navigation bar
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF030303),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  // Initialize background audio playback service with notification controls (mobile only)
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    try {
      await JustAudioBackground.init(
        androidNotificationChannelId: 'com.mazikty.app.channel.audio',
        androidNotificationChannelName: 'مازيكتي للموسيقى',
        androidNotificationChannelDescription: 'التحكم في التشغيل من شاشة القفل',
        // A full-size cover in a notification is slow to decode and can be
        // rejected outright; 512 is what the shade actually shows.
        artDownscaleWidth: 512,
        artDownscaleHeight: 512,
        preloadArtwork: true,
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
        androidNotificationIcon: 'mipmap/ic_launcher',
        notificationColor: const Color(0xFF212121),
      );
    } catch (e) {
      debugPrint('JustAudioBackground init notification: $e');
    }
  }

  // Initialize desktop window management and ensure correct Arabic title
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    try {
      await windowManager.ensureInitialized();
      const windowOptions = WindowOptions(
        size: Size(1280, 720),
        minimumSize: Size(320, 480),
        center: true,
        backgroundColor: Colors.transparent,
        skipTaskbar: false,
        titleBarStyle: TitleBarStyle.normal,
        title: "مازيكتي - Mazikty",
      );
      windowManager.waitUntilReadyToShow(windowOptions, () async {
        await windowManager.show();
        await windowManager.focus();
        await windowManager.setTitle("مازيكتي - Mazikty");
      });
    } catch (e) {
      debugPrint('WindowManager init error: $e');
    }
  }

  runApp(
    const ProviderScope(
      child: MaziktyApp(),
    ),
  );
}

class MaziktyApp extends StatelessWidget {
  const MaziktyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'مازيكتي',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      locale: const Locale('ar', 'EG'),
      supportedLocales: const [
        Locale('ar', 'EG'),
        Locale('ar', ''),
        Locale('en', 'US'),
      ],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          // Third-party widgets still read the legacy theme and the legacy
          // localizations; the bridge maps the material_ui theme onto them so
          // cached_network_image placeholders and the rest keep their styling.
          // ignore: deprecated_member_use
          child: MaterialUiCompatibilityBridge(
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: const MainScaffoldScreen(),
    );
  }
}
