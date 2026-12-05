import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/artist_images.dart';
import 'services/downloads.dart';
import 'services/library.dart';
import 'services/player.dart';
import 'services/settings.dart';
import 'services/updater.dart';
import 'services/user_library.dart';
import 'services/window_state.dart';
import 'sources/archive.dart';
import 'sources/lucida.dart';
import 'sources/khinsider.dart';
import 'sources/musify.dart';
import 'sources/saavn.dart';
import 'sources/soundcloud.dart';
import 'sources/youtube_music.dart';
import 'services/ytdlp.dart';
import 'sources/resolver.dart';
import 'sources/source.dart';
import 'ui/home.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  await WindowState.restore(prefs);
  final settings = SettingsService(prefs);
  final user = await UserLibrary.load();
  final library = LibraryService(user);
  final musify = MusifySource();
  final ytdlp = YtDlp();
  final khinsider = KhinsiderSource();
  final youtube = YouTubeMusicSource();
  final artistImages = ArtistImageService(youtube);
  await artistImages.load();
  final resolver = StreamResolver(musify, ytdlp, khinsider);
  final downloads = DownloadService(resolver);
  final updater = UpdateService();
  String saavnHost() => settings.saavnHost.isEmpty ? SaavnSource.defaultHost : settings.saavnHost;
  final saavn = SaavnSource(quality: settings.saavnQuality, host: saavnHost());
  settings.addListener(() => saavn
    ..quality = settings.saavnQuality
    ..host = saavnHost());
  // Fetch / refresh yt-dlp in the background so YouTube Music and SoundCloud are ready.
  unawaited(ytdlp.update());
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
      Provider<List<OnlineSource>>.value(value: [saavn, youtube, SoundCloudSource(ytdlp), ArchiveSource(), musify, khinsider, LucidaSource()]),
      ChangeNotifierProvider.value(value: downloads),
      ChangeNotifierProvider.value(value: ytdlp),
      ChangeNotifierProvider.value(value: artistImages),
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
      // Denser than Material's defaults, closer to Spotify's proportions.
      visualDensity: VisualDensity.compact,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        scrolledUnderElevation: 0,
        toolbarHeight: 52,
        centerTitle: false,
        titleTextStyle: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: scheme.onSurface),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        height: 60,
        // Spotify marks the current tab with a filled, brighter icon, no pill.
        indicatorColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
              size: 24,
              color: s.contains(WidgetState.selected) ? scheme.onSurface : scheme.onSurfaceVariant,
            )),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontSize: 11,
              fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w400,
              color: s.contains(WidgetState.selected) ? scheme.onSurface : scheme.onSurfaceVariant,
            )),
      ),
      listTileTheme: ListTileThemeData(
        minVerticalPadding: 6,
        titleTextStyle: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: scheme.onSurface),
        subtitleTextStyle: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
      ),
      chipTheme: ChipThemeData(
        labelStyle: TextStyle(fontSize: 13, color: scheme.onSurface),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        shape: const StadiumBorder(),
        showCheckmark: false,
      ),
      searchBarTheme: const SearchBarThemeData(
        constraints: BoxConstraints(minHeight: 44, maxHeight: 44),
        textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 15)),
        hintStyle: WidgetStatePropertyAll(TextStyle(fontSize: 15)),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10)))),
      ),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
