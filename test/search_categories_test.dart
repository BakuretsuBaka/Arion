import 'dart:io';

import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:arion/ui/widgets/browse_categories.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source extends YouTubeMusicSource {
  var fail = false;
  List<DiscoverShelf>? known;

  @override
  List<DiscoverShelf>? get knownCategories => known;

  @override
  Future<List<DiscoverShelf>> categories() async {
    if (fail) throw StateError('down');
    return [
      DiscoverShelf('Genres', [OnlineResult(title: 'Jazz', subtitle: '', kind: ResultKind.collection, collectionType: 'category', collectionId: 'p')], this),
    ];
  }
}

void main() {
  testWidgets('Offline mode shows no moods or genres', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-offline');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Jazz'), findsOneWidget);
    settings.offlineMode = true;
    await tester.pumpAndSettle();
    expect(find.text('Jazz'), findsNothing);
  });

  testWidgets('leaving the clicked search bar for another tab never shows the moods and genres', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-leave');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    settings.addRecentSearch('sunshine');
    var tab = 0;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [_Source()]),
      ],
      child: MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: IndexedStack(index: tab, children: const [SearchTab(), Text('At home')]),
            bottomNavigationBar: Row(children: [
              TextButton(onPressed: () => setState(() => tab = 0), child: const Text('Search tab')),
              TextButton(onPressed: () => setState(() => tab = 1), child: const Text('Home tab')),
            ]),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    Future<TestGesture> press(Finder on) async {
      final mouse = await tester.startGesture(tester.getCenter(on), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      return mouse;
    }

    await (await press(find.byType(TextField))).up();
    await tester.pumpAndSettle();
    expect(find.text('sunshine'), findsOneWidget);
    final mouse = await press(find.text('Home tab'));
    expect(find.text('sunshine'), findsOneWidget);
    expect(find.text('Jazz'), findsNothing);
    await mouse.up();
    await tester.pump();
    expect(find.text('At home'), findsOneWidget);
    await tester.pumpAndSettle();
    // Back again, the bar is no longer clicked.
    await (await press(find.text('Search tab'))).up();
    await tester.pumpAndSettle();
    expect(find.text('Jazz'), findsOneWidget);
    // Selecting its text and letting go outside keeps it clicked.
    final drag = await press(find.byType(TextField));
    await drag.moveTo(tester.getCenter(find.text('Home tab')));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('sunshine'), findsOneWidget);
    // A click next to it leaves it.
    await (await press(find.text('Search tab'))).up();
    await tester.pumpAndSettle();
    expect(find.text('Jazz'), findsOneWidget);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('moods and genres show as chips; without them, what was there before', (tester) async {
    final source = _Source();
    Widget page(Key key) => MaterialApp(home: Scaffold(body: BrowseCategories(key: key, source: source, fallback: const Text('recent'))));
    await tester.pumpWidget(page(const ValueKey(1)));
    await tester.pumpAndSettle();
    expect(find.text('Genres'), findsOneWidget);
    expect(find.widgetWithText(InkWell, 'Jazz'), findsOneWidget);
    // Ink paints on the page behind, and showed through other tabs.
    expect(find.byType(Ink), findsNothing);
    // Once read, they are there from the first frame.
    source.known = [DiscoverShelf('Moods', const [], source)];
    await tester.pumpWidget(page(const ValueKey(3)));
    expect(find.text('recent'), findsNothing);
    await tester.pumpAndSettle();
    source
      ..known = null
      ..fail = true;
    await tester.pumpWidget(page(const ValueKey(2)));
    await tester.pumpAndSettle();
    expect(find.text('recent'), findsOneWidget);
  });
}
