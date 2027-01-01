import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/recent_item.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/podcast_pages.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:arion/ui/widgets/hide_keyboard.dart';
import 'package:arion/ui/widgets/recent_item_tile.dart';
import 'package:arion/ui/widgets/result_cards.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  final played = <String>[], queued = <String>[];
  Track? _current;
  @override
  Track? get current => _current;
  void start(Track track) {
    _current = track;
    notifyListeners();
  }

  @override
  bool get shuffle => false;
  @override
  bool get shuffleSetting => false;
  @override
  bool get offlineMode => false;
  @override
  bool canPlay(Track track) => true;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #addToQueue) {
      queued.add((invocation.positionalArguments.single as Track).id);
      return null;
    }
    if (invocation.memberName != #playQueue) return super.noSuchMethod(invocation);
    played.add((invocation.positionalArguments.single as List<Track>).single.id);
    return Future<void>.value();
  }
}

OnlineResult _album(String name) => OnlineResult(title: name, subtitle: 'Paper Ferries', kind: ResultKind.collection, collectionId: name);

Track _song() => Track(id: 'saavn:1', title: 'Ferry', artist: 'Paper Ferries', origin: TrackOrigin.saavn, uri: 'https://a.invalid/x', explicit: true);

class _Source extends OnlineSource {
  @override
  String get id => 'made-up';
  @override
  String get name => 'Made up';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.album;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [_album('Harbour')];
  @override
  Future<List<Track>> expand(OnlineResult result) async => const [];
}

void main() {
  Future<SettingsService> settingsWith([Map<String, Object> values = const {}]) async {
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false, ...values});
    return SettingsService(await SharedPreferences.getInstance());
  }

  test('what was opened is kept newest first, once, and survives a restart', () async {
    final settings = await settingsWith();
    settings
      ..addRecentItem(RecentItem.song(_song()))
      ..addRecentItem(RecentItem.page('made-up', _album('Harbour')))
      ..addRecentItem(RecentItem.song(_song()));
    final again = SettingsService(await SharedPreferences.getInstance()).recentItems;
    expect(again.map((i) => i.key), ['song:saavn:1', 'collection:made-up:Harbour']);
    expect(again.first.track!.explicit, isTrue);
    expect(again.last.result!.subtitle, 'Paper Ferries');
    for (var i = 0; i < 30; i++) {
      settings.addRecentItem(RecentItem.page('made-up', _album('$i')));
    }
    expect(settings.recentItems, hasLength(20));
    settings.clearRecentSearches();
    expect(settings.recentItems, isEmpty);
    expect((await settingsWith({'recentItems': <String>['not json', '{}']})).recentItems, isEmpty);
  });

  testWidgets('dragging the results puts the keyboard away on a phone, not on a computer', (tester) async {
    bool focused() => tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus;
    Future<void> scrolls(TargetPlatform platform, {required bool open}) async {
      debugDefaultTargetPlatformOverride = platform;
      final kind = open ? PointerDeviceKind.trackpad : PointerDeviceKind.touch;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: HideKeyboardOnScroll(child: Column(children: [
        const SearchBar(),
        SizedBox(height: 50, child: ListView(key: const Key('chips'), scrollDirection: Axis.horizontal, children: const [SizedBox(width: 5000)])),
        Expanded(child: ListView(key: const Key('results'), children: const [SizedBox(height: 5000)])),
      ])))));
      await tester.tap(find.byType(SearchBar));
      await tester.pump();
      await tester.drag(find.byKey(const Key('chips')), const Offset(-100, 0), kind: kind);
      await tester.pump();
      expect(focused(), isTrue, reason: '$platform');
      await tester.drag(find.byKey(const Key('results')), const Offset(0, -100), kind: kind);
      await tester.pumpAndSettle();
      expect(focused(), open, reason: '$platform');
      expect(tester.testTextInput.isVisible, open, reason: '$platform');
      // Tapping the field brings it back.
      await tester.tap(find.byType(SearchBar));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue, reason: '$platform');
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    }

    await scrolls(TargetPlatform.iOS, open: false);
    await scrolls(TargetPlatform.android, open: false);
    await scrolls(TargetPlatform.macOS, open: true);
  });

  testWidgets('an album opened from the results is listed, and ✕ takes it off', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-recent');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final settings = await settingsWith({'recentSearches': <String>['harb']});
    final player = _Player();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    await tester.enterText(find.byType(EditableText), 'harbour');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.ancestor(of: find.widgetWithText(CollectionCard, 'Harbour'), matching: find.byType(HideKeyboardOnScroll)), findsWidgets);
    await tester.tap(find.widgetWithText(CollectionCard, 'Harbour').first);
    await tester.pumpAndSettle();
    expect(settings.recentItems.single.result!.title, 'Harbour');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(RecentItemTile, 'Album • Paper Ferries'), findsOneWidget);
    // What you typed before is still there.
    expect(find.text('harb'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(RecentItemTile), matching: find.byTooltip('Remove')));
    await tester.pumpAndSettle();
    expect(find.byType(RecentItemTile), findsNothing);
    expect(settings.recentItems, isEmpty);
    expect(find.text('harb'), findsOneWidget);

    // Offline, a song that isn't on this device is left out.
    settings
      ..addRecentItem(RecentItem.song(_song()))
      ..offlineMode = false;
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ferry'));
    await tester.pumpAndSettle();
    expect(player.played, ['saavn:1']);
    settings.offlineMode = true;
    await tester.pumpAndSettle();
    expect(find.text('Ferry'), findsNothing);
  });

  testWidgets('offline, downloaded episodes are on Home and found in search', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-episodes-offline');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final podcasts = (await tester.runAsync(() => PodcastLibrary.load(directory)))!;
    Track episode(String n) => Track(id: 'podcast:$n', title: 'Talk $n', artist: 'Host', album: 'Harbour Show', origin: TrackOrigin.podcast, uri: 'https://a.invalid/$n', albumId: 'https://a.invalid/feed');
    final file = File('${directory.path}/a.mp3')..writeAsStringSync('x');
    user
      ..setOffline(user.savedEpisodes, true)
      ..toggleSavedEpisode(episode('one'))
      ..toggleSavedEpisode(episode('two'))
      ..markDownloaded(episode('one'), file.path);
    expect(user.downloadedEpisodes.map((t) => t.title), ['Talk one']);
    podcasts
      ..report(episode('one'), const Duration(minutes: 1), const Duration(hours: 1))
      ..report(episode('two'), const Duration(minutes: 1), const Duration(hours: 1));
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final settings = await settingsWith({'searchCategories': false, 'podcasts': true});
    settings.offlineMode = true;
    final player = _Player();
    Future<void> show(Widget page) => tester.pumpWidget(MultiProvider(
      key: UniqueKey(),
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: podcasts),
        ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: MaterialApp(home: Scaffold(body: page)),
    ));
    await show(const CustomScrollView(slivers: [PodcastShelves(offline: true)]));
    expect(find.text('Continue listening'), findsOneWidget);
    expect(find.text('Downloaded episodes'), findsOneWidget);
    expect(find.text('Talk one'), findsNWidgets(2));
    expect(find.text('Talk two'), findsNothing);
    await show(const SearchTab());
    await tester.enterText(find.byType(TextField).first, 'harbour');
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.text('Talk one'), findsOneWidget);
    expect(find.text('Talk two'), findsNothing);
    settings.podcasts = false;
    await show(const CustomScrollView(slivers: [PodcastShelves(offline: true)]));
    expect(find.text('Downloaded episodes'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  });

  testWidgets('offline, downloaded songs stay listed; switched off, podcasts are left out', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-recent-offline');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final file = File('${directory.path}/a.mp3')..writeAsStringSync('x');
    user
      ..like(_song())
      ..markDownloaded(_song(), file.path);
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final settings = await settingsWith({'searchCategories': false, 'podcasts': true});
    settings
      ..addRecentItem(RecentItem.page('made-up', OnlineResult(title: 'My Show', subtitle: 'Host', kind: ResultKind.collection, podcast: true, pageUrl: 'https://a.invalid/feed', collectionId: 's')))
      ..addRecentItem(RecentItem.song(_song()))
      ..addRecentItem(RecentItem.song(Track(id: 'saavn:2', title: 'Elsewhere', origin: TrackOrigin.saavn, uri: 'https://a.invalid/y')));
    final player = _Player();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    await tester.pumpAndSettle();
    expect(find.text('My Show'), findsOneWidget);
    settings.podcasts = false;
    await tester.pumpAndSettle();
    expect(find.text('My Show'), findsNothing);
    expect(find.text('Ferry'), findsOneWidget);
    settings.podcasts = true;
    await tester.pumpAndSettle();
    expect(find.text('My Show'), findsOneWidget);
    settings.offlineMode = true;
    await tester.pumpAndSettle();
    expect(find.text('Ferry'), findsOneWidget);
    expect(find.text('Elsewhere'), findsNothing);
    expect(find.text('My Show'), findsNothing);
    await tester.tap(find.text('Ferry'));
    await tester.pumpAndSettle();
    expect(player.played, ['saavn:1']);
    settings.clearRecentSearches();
    await tester.pumpAndSettle();
    expect(find.text('Ferry'), findsNothing);
    // The search bar's hint, and the page's.
    expect(find.text('Search your library'), findsNWidgets(2));
  });

  testWidgets('tapping a recent song keeps the list, with the song marked, until Cancel', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-recent');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final settings = await settingsWith();
    settings.addRecentItem(RecentItem.song(_song()));
    final player = _Player();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    expect(find.text('Cancel'), findsNothing);
    await tester.tap(find.byType(EditableText));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('Ferry'));
    player.start(_song());
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.byType(RecentItemTile), findsOneWidget);
    final title = tester.widget<Text>(find.text('Ferry'));
    expect(title.style?.color, Theme.of(tester.element(find.text('Ferry'))).colorScheme.primary);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsNothing);
  });

  testWidgets('a recent song swiped right goes into the queue, on touch screens only', (tester) async {
    final settings = await settingsWith();
    settings.addRecentItem(RecentItem.song(_song()));
    final player = _Player();
    Future<void> swipe() async {
      await tester.pumpWidget(MultiProvider(
        key: UniqueKey(),
        providers: [
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider.value(value: settings),
          Provider<List<OnlineSource>>.value(value: [_Source()]),
        ],
        child: MaterialApp(home: Scaffold(body: RecentItemTile(item: settings.recentItems.single))),
      ));
      await tester.timedDrag(find.text('Ferry'), const Offset(200, 0), const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    await swipe();
    expect(player.queued, [_song().id]);
    expect(player.played, isEmpty);
    expect(settings.recentItems, hasLength(1));
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await swipe();
    debugDefaultTargetPlatformOverride = null;
    expect(player.queued, hasLength(1));
  });
}
