import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/downloads.dart';
import 'services/library.dart';
import 'services/player.dart';
import 'services/settings.dart';
import 'services/updater.dart';
import 'services/user_library.dart';
import 'sources/archive.dart';
import 'sources/lucida.dart';
import 'sources/musify.dart';
import 'sources/saavn.dart';
import 'sources/resolver.dart';
import 'sources/source.dart';
import 'ui/home.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final settings = SettingsService(await SharedPreferences.getInstance());
  final user = await UserLibrary.load();
  final library = LibraryService(user);
  final musify = MusifySource();
  final resolver = StreamResolver(musify);
  final downloads = DownloadService(resolver);
  final updater = UpdateService();
  final saavn = SaavnSource(quality: settings.saavnQuality);
  settings.addListener(() => saavn.quality = settings.saavnQuality);
  downloads.onDownloaded = user.markDownloaded;
  // Liked Songs are kept offline: liking downloads, unliking deletes the copy.
  user.onLiked = (tracks) {
    if (!settings.downloadLiked) return;
    for (final t in tracks.where((t) => t.isDownloadable)) {
      downloads.download(t, settings.downloadFolder);
    }
  };
  user.onWantOffline = (tracks) {
    for (final t in tracks.where((t) => t.isDownloadable)) {
      downloads.download(t, settings.downloadFolder);
    }
  };
  user.onUnliked = downloads.forget;
  downloads.onCompleted = () {
    final folders = settings.libraryFolders;
    final dl = settings.downloadFolder;
    library.scan(folders.any((f) => dl.startsWith(f)) ? folders : [...folders, dl]);
  };
  library.scan([...settings.libraryFolders, settings.downloadFolder]);
  if (settings.autoUpdate) updater.check();

  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: user),
      ChangeNotifierProvider.value(value: library),
      Provider<List<OnlineSource>>.value(value: [saavn, ArchiveSource(), musify, LucidaSource()]),
      ChangeNotifierProvider.value(value: downloads),
      ChangeNotifierProvider.value(value: updater),
      ChangeNotifierProvider(create: (_) => PlayerService(user, resolver)),
    ],
    child: const ArionApp(),
  ));
}

class ArionApp extends StatelessWidget {
  const ArionApp({super.key});

  ThemeData _theme(Color seed, Brightness b, bool pureBlack) {
    var scheme = ColorScheme.fromSeed(seedColor: seed, brightness: b);
    if (b == Brightness.dark && pureBlack) {
      scheme = scheme.copyWith(surface: Colors.black, surfaceContainer: const Color(0xFF0E0E0E));
    }
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(backgroundColor: scheme.surface, scrolledUnderElevation: 0),
      navigationBarTheme: NavigationBarThemeData(backgroundColor: scheme.surfaceContainer, height: 72),
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SettingsService>();
    return MaterialApp(
      title: 'Arion',
      debugShowCheckedModeBanner: false,
      themeMode: s.themeMode,
      theme: _theme(s.accent, Brightness.light, false),
      darkTheme: _theme(s.accent, Brightness.dark, s.pureBlack),
      home: const HomePage(),
    );
  }
}
