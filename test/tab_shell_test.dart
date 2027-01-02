import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/archive_account.dart';
import 'package:arion/services/auto_backup.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/genre_lookup.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/updater.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/radio_browser.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/artist_page.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:arion/ui/home.dart';
import 'package:arion/ui/jam_sheet.dart';
import 'package:arion/ui/now_playing.dart';
import 'package:arion/ui/playlist_page.dart';
import 'package:arion/ui/queue_page.dart';
import 'package:arion/ui/search_request.dart';
import 'package:arion/ui/settings_page.dart';
import 'package:arion/ui/widgets/mini_player.dart';
import 'package:arion/ui/widgets/sheet_route.dart';
import 'package:arion/ui/widgets/tab_shell.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:arion/ui/write_genres_dialog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track, Playlist;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
  @override
  Future<void> seek(Duration duration) async {}
}

class _NoLyrics extends ChangeNotifier implements LyricsService {
  @override
  int get searchRevision => 0;

  @override
  Lyrics? cached(Track t) => null;
  @override
  bool knownMissing(Track t) => true;
  @override
  bool isLoading(Track t) => false;
  @override
  bool justFailed(Track t) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoPhotos extends ChangeNotifier implements ArtistImageService {
  @override
  String? cachedPathFor(String name) => null;
  @override
  String? pathFor(String name) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Answers when told to.
class _Slow extends OnlineSource {
  final answers = <Completer<List<OnlineResult>>>[];
  @override
  String get id => 'saavn';
  @override
  String get name => 'Slow';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.abc;
  @override
  Future<List<OnlineResult>> searchArtists(String query) {
    answers.add(Completer());
    return answers.last.future;
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async => ArtistPageData(const [], const []);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Genres implements GenreLookup {
  final answer = Completer<List<String>>();
  @override
  Future<List<String>> ensure(Track t) => answer.future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OneSong extends ChangeNotifier implements LibraryService {
  _OneSong(this.tracks);
  @override
  final List<Track> tracks;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SettingsService settings;
  late UserLibrary user;
  late SheetHeroController covers;
  final song = Track(id: 'saavn:a', title: 'Paper Lanterns', artist: 'The Night Ferries', album: 'Harbour', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3');

  // On macOS and Windows the home page listens for links, also while the tests
  // run there. Not left to fail: a test that takes the page away would see it.
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger.setMockStreamHandler(
          const EventChannel('com.llfbandit.app_links/events'),
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
  });

  Future<void> start(WidgetTester tester, {Size size = const Size(390, 844), Map<String, Object> prefs = const {}, List<OnlineSource> sources = const []}) async {
    final dir = Directory.systemTemp.createTempSync('arion-tabs');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({'offlineMode': true, 'startPage': 'library', ...prefs});
    final store = await SharedPreferences.getInstance();
    settings = SettingsService(store)..setupPending = false;
    user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    user.createPlaylist('Evenings');
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    await tester.runAsync(() => player.playQueue([song]));
    final history = (await tester.runAsync(() => ListeningHistory.load(File('${dir.path}/history.json'))))!;
    covers = SheetHeroController();
    addTearDown(covers.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider(create: (_) => LibraryService(user)),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
        ChangeNotifierProvider(create: (_) => DownloadService(resolver)),
        ChangeNotifierProvider(create: (_) => UpdateService()),
        ChangeNotifierProvider(create: (_) => ArchiveAccount(store)),
        ChangeNotifierProvider<ArtistImageService>.value(value: _NoPhotos()),
        Provider<List<OnlineSource>>.value(value: sources),
        ChangeNotifierProvider.value(value: history),
        ChangeNotifierProvider.value(value: PodcastLibrary(File('${dir.path}/podcasts.json'))),
        ChangeNotifierProvider(create: (_) => JamService(player, const [])),
        Provider(create: (_) => RadioBrowser()),
        ChangeNotifierProvider(create: (_) => YtDlp()),
        ChangeNotifierProvider(create: (_) => AutoBackup(settings, () async => {})),
        Provider(create: (_) => SearchRequests(), dispose: (_, r) => r.dispose()),
      ],
      child: MaterialApp(
        builder: (_, child) => HeroControllerScope(controller: covers, child: child!),
        home: const HomePage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder onScreen(Finder f) => f.hitTestable();
  final bar = find.byType(NavigationBar);
  Rect cover(WidgetTester tester) => tester.getRect(find.descendant(of: find.byType(MiniPlayer), matching: find.byType(Hero)));
  Future<void> tab(WidgetTester tester, String name) async {
    await tester.tap(find.descendant(of: bar, matching: find.text(name)));
    await tester.pumpAndSettle();
  }

  Future<void> openPlaylist(WidgetTester tester) async {
    await tester.tap(onScreen(find.text('Evenings')));
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(PlaylistPage)), findsOneWidget);
  }

  final touch = TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android});

  testWidgets('the bars stay where they are while a page comes and goes', (tester) async {
    await start(tester);
    final at = cover(tester), below = tester.getRect(bar);
    await tester.tap(onScreen(find.text('Evenings')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      expect((cover(tester), tester.getRect(bar)), (at, below));
    }
    await tester.pumpAndSettle();
    expect(find.byType(Hero), findsOneWidget);
    await tester.binding.handlePopRoute();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      expect((cover(tester), tester.getRect(bar)), (at, below));
    }
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistPage), findsNothing);
  }, variant: touch);

  testWidgets('each tab keeps its pages; tapped again it goes to its start', (tester) async {
    await start(tester);
    await openPlaylist(tester);
    await tab(tester, 'Home');
    expect(onScreen(find.byType(PlaylistPage)), findsNothing);
    openAlbumOf(tester.element(bar), song);
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(CollectionPage)), findsOneWidget);
    await tab(tester, 'Your Library');
    expect(onScreen(find.byType(PlaylistPage)), findsOneWidget);
    await tab(tester, 'Your Library');
    expect(find.byType(PlaylistPage), findsNothing);
    await tab(tester, 'Home');
    expect(onScreen(find.byType(CollectionPage)), findsOneWidget);
  }, variant: touch);

  testWidgets('Search tapped again goes back to its start', (tester) async {
    await start(tester);
    final box = onScreen(find.byType(EditableText));
    await tab(tester, 'Search');
    await tester.enterText(box, 'paper');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(onScreen(find.text('Cancel')), findsOneWidget);
    // Left and come back to, it is as it was.
    await tab(tester, 'Your Library');
    await tab(tester, 'Search');
    expect(tester.widget<EditableText>(box).controller.text, 'paper');
    openAlbumOf(tester.element(bar), song);
    await tester.pumpAndSettle();
    await tab(tester, 'Search');
    expect(find.byType(CollectionPage), findsNothing);
    expect(tester.widget<EditableText>(box).controller.text, '');
    expect(onScreen(find.text('Cancel')), findsNothing);
  }, variant: touch);

  testWidgets('back closes the pages of the tab, goes to the first tab, then leaves', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await start(tester);
    await openPlaylist(tester);
    var left = 0;
    // Android asks before the button is pressed.
    bool? handled;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') left++;
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') handled = call.arguments as bool;
      return null;
    });
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await back();
    expect(find.byType(PlaylistPage), findsNothing);
    expect(tester.widget<NavigationBar>(bar).selectedIndex, 3);
    await back();
    expect((tester.widget<NavigationBar>(bar).selectedIndex, left), (0, 0));
    if (defaultTargetPlatform == TargetPlatform.android) expect(handled, isFalse);
    openAlbumOf(tester.element(bar), song);
    await tester.pumpAndSettle();
    if (defaultTargetPlatform == TargetPlatform.android) expect(handled, isTrue);
    await back();
    expect(left, 0);
    await back();
    expect(left, 1);
  }, variant: touch);

  testWidgets('from the large player and the queue, a page opens in the tab', (tester) async {
    await start(tester);
    for (final queue in [false, true]) {
      await tester.tap(find.descendant(of: find.byType(MiniPlayer), matching: find.text('Paper Lanterns')));
      await tester.pumpAndSettle();
      expect(onScreen(bar), findsNothing);
      if (queue) {
        openQueue(tester.element(find.byType(NowPlayingPage)));
        await tester.pumpAndSettle();
      }
      openAlbumOf(tester.element(queue ? find.byType(QueuePage) : find.byType(NowPlayingPage)), song);
      await tester.pumpAndSettle();
      expect(find.byType(NowPlayingPage), findsNothing);
      expect(find.byType(QueuePage), findsNothing);
      expect(onScreen(find.byType(CollectionPage)), findsOneWidget);
      expect(onScreen(bar), findsOneWidget);
      // The second time it is open already, below.
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CollectionPage), findsNothing);
  }, variant: touch);

  testWidgets('sheets and menus cover the bars', (tester) async {
    await start(tester);
    await tester.longPress(onScreen(find.text('Evenings')));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(BottomSheet)).bottom, 844);
    expect(onScreen(bar), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(onScreen(find.byTooltip('Show menu')));
    await tester.pumpAndSettle();
    // Closes it, rather than opening the player.
    await tester.tap(find.descendant(of: find.byType(MiniPlayer), matching: find.text('Paper Lanterns')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(NowPlayingPage), findsNothing);
    expect(find.text('Rescan library'), findsNothing);
  }, variant: touch);

  testWidgets('taking its own tab out of the bar doesn’t close Settings', (tester) async {
    await start(tester);
    await tester.tap(onScreen(find.byTooltip('Show menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(onScreen(bar), findsOneWidget);
    settings.setInBar('library', false, wide: false);
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(SettingsPage)), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(tester.widget<NavigationBar>(bar).selectedIndex, 0);
    // Reached from the menu now, over the tab.
    settings.setInBar('library', true, wide: false);
    await tester.pumpAndSettle();
    await tab(tester, 'Your Library');
    expect(onScreen(find.text('Evenings')), findsOneWidget);
  }, variant: touch);

  Future<void> openSettings(WidgetTester tester) async {
    Navigator.of(tester.element(onScreen(find.byType(MiniPlayer)).first)).push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
    await tester.pumpAndSettle();
  }

  final menus = find.byWidgetPredicate((w) => w is ListTile && w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('settings '));
  // The page on top: the one below keeps its own.
  Finder searchBox() => onScreen(find.byType(EditableText));

  testWidgets('on a phone each menu of Settings is a page, and the search finds every setting from any', (tester) async {
    await start(tester);
    final before = settings.gapless;
    await openSettings(tester);
    expect(find.byType(SwitchListTile), findsNothing);
    final names = [for (final e in menus.evaluate()) ((e.widget as ListTile).title! as Text).data!];
    expect(names, containsAllInOrder(['Appearance', 'Player & playback', 'Lyrics']));
    for (final name in ['Appearance', 'Lyrics', 'Podcasts', 'Backup', 'About']) {
      await tester.ensureVisible(find.descendant(of: menus, matching: find.text(name)));
      await tester.pumpAndSettle();
      await tester.tap(onScreen(find.text(name)));
      await tester.pumpAndSettle();
      expect(onScreen(find.widgetWithText(AppBar, name)), findsOneWidget);
      expect(onScreen(menus), findsNothing);
      expect(tester.takeException(), isNull, reason: name);
      // Something from another menu.
      await tester.enterText(searchBox(), 'gapless');
      await tester.pumpAndSettle();
      expect(onScreen(find.text('Player & playback')), findsOneWidget);
      await tester.tap(onScreen(find.text('Gapless playback')));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(onScreen(find.widgetWithText(AppBar, 'Settings')), findsOneWidget);
    }
    // Switched once by each: an odd number.
    expect(settings.gapless, !before);
  }, variant: touch);

  testWidgets('in a wide window the menus of Settings stay beside what is in them', (tester) async {
    await start(tester, size: const Size(1200, 800));
    await openSettings(tester);
    expect(onScreen(menus), findsWidgets);
    expect(onScreen(find.text('Theme')), findsOneWidget);
    await tester.tap(onScreen(find.text('Lyrics')));
    await tester.pumpAndSettle();
    expect(onScreen(find.text('Theme')), findsNothing);
    expect(onScreen(find.text('Word-by-word lyrics')), findsOneWidget);
    await tester.enterText(searchBox(), 'accent');
    await tester.pumpAndSettle();
    expect(onScreen(find.text('Accent colour')), findsOneWidget);
    expect(onScreen(find.text('Word-by-word lyrics')), findsNothing);
    // A menu ends the search.
    await tester.ensureVisible(find.text('Backup'));
    await tester.pumpAndSettle();
    await tester.tap(onScreen(find.text('Backup')));
    await tester.pumpAndSettle();
    expect(onScreen(find.text('Import from a backup')), findsOneWidget);
    expect(tester.widget<EditableText>(searchBox()).controller.text, '');
    // Made narrow, it is the phone's list.
    tester.view.physicalSize = const Size(500, 800);
    await tester.pumpAndSettle();
    expect(onScreen(find.text('Import from a backup')), findsNothing);
    expect(onScreen(menus), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a dialog of the first start stays when a page opens, and nothing behind a dialog is on top', (tester) async {
    await start(tester);
    await openPlaylist(tester);
    final page = tester.element(find.byType(PlaylistPage));
    expect(onTop(page), isTrue);
    showDialog<void>(context: page, routeSettings: TabShell.stays, builder: (_) => const Text('Asked'));
    await tester.pumpAndSettle();
    expect(onTop(page), isFalse);
    openAlbumOf(page, song);
    await tester.pumpAndSettle();
    expect(find.text('Asked'), findsOneWidget);
    expect(find.byType(CollectionPage), findsOneWidget);
  }, variant: touch);

  testWidgets('an open page stays when a tablet is turned', (tester) async {
    await start(tester, size: const Size(800, 1100));
    await openPlaylist(tester);
    tester.view.physicalSize = const Size(1100, 800);
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(PlaylistPage)), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: touch);

  testWidgets('on a computer a page covers the window, with a bar of its own', (tester) async {
    await start(tester, size: const Size(1200, 800));
    await openPlaylist(tester);
    expect(find.byType(TabShell), findsNothing);
    expect(onScreen(find.byType(NavigationRail)), findsNothing);
    expect(onScreen(find.byType(MiniPlayer)), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  /// Asks the sources, which only the lookup needs to be online for.
  void lookUp(BuildContext context) {
    settings.offlineMode = false;
    openArtistOf(context, song);
    settings.offlineMode = true;
  }

  testWidgets('an artist looked up for a tab that is gone opens nothing', (tester) async {
    for (final found in [true, false]) {
      final source = _Slow();
      await start(tester, sources: [source]);
      await openPlaylist(tester);
      lookUp(tester.element(find.byType(PlaylistPage)));
      await tab(tester, 'Home');
      expect(source.answers, hasLength(1));
      settings.setInBar('library', false, wide: false);
      await tester.pumpAndSettle();
      source.answers.single.complete([
        if (found) OnlineResult(title: 'The Night Ferries', subtitle: '', kind: ResultKind.artist, collectionId: '1'),
      ]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ArtistPage), findsNothing);
      expect(find.byType(CollectionPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  }, variant: touch);

  testWidgets('two tabs can look up the same artist at once', (tester) async {
    final source = _Slow();
    await start(tester, sources: [source]);
    await openPlaylist(tester);
    final page = tester.element(find.byType(PlaylistPage));
    lookUp(page);
    lookUp(page);
    await tester.pump();
    expect(source.answers, hasLength(1), reason: 'a double click asks once');
    await tab(tester, 'Home');
    lookUp(tester.element(bar));
    await tester.pump();
    expect(source.answers, hasLength(2));
    for (final a in source.answers) {
      a.complete(const []);
    }
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(CollectionPage)), findsOneWidget);
    await tab(tester, 'Your Library');
    expect(onScreen(find.byType(CollectionPage)), findsOneWidget);
  }, variant: touch);

  testWidgets('an artist asked for in the large player opens in the tab that was on screen', (tester) async {
    final source = _Slow();
    await start(tester, sources: [source]);
    Future<void> ask() async {
      NowPlayingPage.open(Navigator.of(tester.element(find.byType(HomePage))));
      await tester.pumpAndSettle();
      final player = tester.element(find.byType(NowPlayingPage));
      final root = Navigator.of(player);
      lookUp(player);
      root.pop();
      await tester.pumpAndSettle();
    }

    await ask();
    await tab(tester, 'Home');
    source.answers.single.complete(const []);
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(CollectionPage)), findsNothing);
    await tab(tester, 'Your Library');
    expect(onScreen(find.byType(CollectionPage)), findsOneWidget);
    // Nowhere once that tab is gone.
    await tab(tester, 'Your Library');
    await ask();
    await tab(tester, 'Home');
    settings.setInBar('library', false, wide: false);
    await tester.pumpAndSettle();
    source.answers.last.complete(const []);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(CollectionPage), findsNothing);
  }, variant: touch);

  testWidgets('writing genres closes its own dialog, not the player opened over it', (tester) async {
    await start(tester);
    final dir = Directory.systemTemp.createTempSync('arion-genres');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    final genres = GenreLookup.shared = _Genres();
    addTearDown(() => GenreLookup.shared = null);
    late BuildContext context;
    final root = Navigator.of(tester.element(find.byType(HomePage)));
    root.push(MaterialPageRoute<void>(builder: (_) => MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryService>.value(value: _OneSong([Track(id: 'local:a', title: 'A', artist: 'B', origin: TrackOrigin.local, path: file.path)])),
      ],
      child: Builder(builder: (c) {
        context = c;
        return const Text('from here');
      }),
    )));
    await tester.pumpAndSettle();
    writeGenresIntoFiles(context);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Write genres'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Stop'), findsOneWidget);
    NowPlayingPage.open(root);
    await tester.pump(const Duration(seconds: 1));
    genres.answer.complete(const []);
    await tester.pumpAndSettle();
    expect(onScreen(find.byType(NowPlayingPage)), findsOneWidget);
    expect(find.text('Stop', skipOffstage: false), findsNothing);
    root.pop();
    await tester.pumpAndSettle();
    expect(find.text('from here'), findsOneWidget);
  }, variant: touch);

  test('pages are opened with openPage or wholeScreen, so none hides the bars by accident', () {
    // Those that open from a page itself, which is always in its tab.
    const fromPages = {'smart_playlists.dart', 'settings_page.dart', 'for_you_tab.dart', 'search_tab.dart', 'radio_tab.dart', 'library_tab.dart', 'browse_categories.dart', 'playlist_import_page.dart', 'home.dart'};
    final found = <String>{
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') && RegExp(r'Navigator\.push\(|Navigator\.of\([^)]*\)\s*\.push|\bnavigator\.push\(').hasMatch(file.readAsStringSync())) file.uri.pathSegments.last,
    };
    expect(found.difference(fromPages), {'now_playing.dart', 'jam_player.dart'});
  });
}
