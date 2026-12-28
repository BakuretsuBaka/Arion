import 'dart:async';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/core/track_query.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CollectionsSource extends OnlineSource {
  _CollectionsSource(this.id);

  @override
  final String id;
  @override
  String get name => id;
  @override
  String get description => id;
  @override
  IconData get icon => Icons.album;

  final pending = <String, Completer<List<OnlineResult>>>{};
  final cancellations = <String, RequestCancellation?>{};

  @override
  Future<List<OnlineResult>> search(String query) async => const [];

  @override
  Future<List<OnlineResult>> searchAlbums(String query) {
    cancellations[query] = RequestCancellation.current;
    return pending.putIfAbsent(query, Completer<List<OnlineResult>>.new).future;
  }

  void answer(String query, String title) {
    pending[query]!.complete([
      OnlineResult(
        title: title,
        subtitle: '',
        kind: ResultKind.collection,
        collectionId: title,
      ),
    ]);
  }
}

class _OneSong extends _CollectionsSource {
  _OneSong() : super('one-song');

  var asked = 0;

  @override
  Future<List<OnlineResult>> search(String query) async {
    asked++;
    final track = Track(id: 'saavn:later', title: 'Downloaded later', artist: 'x', origin: TrackOrigin.saavn, uri: 'https://a.invalid/x');
    return [OnlineResult(title: 'Downloaded later', subtitle: 'x', kind: ResultKind.track, track: track)];
  }

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => const [];
}

void main() {
  testWidgets('a format search looks at the files again, without asking the source again', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-format');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final source = _OneSong();
    String? file;
    FieldQuery.fileOf = (t) => file;
    addTearDown(() => FieldQuery.fileOf = null);
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    Future<void> search(String q) async {
      await tester.enterText(find.byType(EditableText), q);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await search('later format:flac');
    expect(find.text('Downloaded later'), findsNothing);
    final asked = source.asked;
    file = '/downloads/later.flac';
    await search('something');
    await search('later format:flac');
    expect(find.text('Downloaded later'), findsWidgets);
    expect(source.asked, asked + 1); // only for "something"
  });

  testWidgets(
    'a fast source renders while a slow one is pending and obsolete results are ignored',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'arion-search-progress',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final user = (await tester.runAsync(
        () => UserLibrary.load(directory: directory),
      ))!;
      final library = LibraryService(user);
      addTearDown(library.dispose);
      final fast = _CollectionsSource('fast-test');
      final slow = _CollectionsSource('slow-test');

      SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': false, 'smartPlaylists': false});
      final settings = SettingsService(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: library),
            Provider<List<OnlineSource>>.value(value: [fast, slow]),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SearchTab(initialQuery: 'first-query-fixture'),
            ),
          ),
        ),
      );
      await tester.pump();
      fast.answer('first-query-fixture', 'Fast album');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Fast album'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      await tester.enterText(find.byType(EditableText), 'second-query-fixture');
      await tester.pump(const Duration(milliseconds: 500));
      expect(slow.cancellations['first-query-fixture']?.isCancelled, isTrue);
      slow.answer('first-query-fixture', 'Obsolete album');
      fast.answer('second-query-fixture', 'New album');
      slow.answer('second-query-fixture', 'Slow new album');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('New album'), findsOneWidget);
      expect(find.text('Obsolete album'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('one source’s view stops showing progress when that source has answered', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-source');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final done = _CollectionsSource('saavn'), slow = _CollectionsSource('musify');
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [done, slow]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab(initialQuery: 'nothing-here'))),
    ));
    await tester.pump();
    done.pending['nothing-here']!.complete(const []);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Saavn'));
    await tester.pump();
    expect(find.text('No results on this source'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.scrollUntilVisible(find.widgetWithText(ChoiceChip, 'Musify'), 200, scrollable: find.ancestor(of: find.widgetWithText(ChoiceChip, 'Saavn'), matching: find.byType(Scrollable)).first);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Musify'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    slow.pending['nothing-here']!.complete(const []);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a source’s chip searches that source only; All then asks the rest', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-only');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final saavn = _CollectionsSource('saavn'), musify = _CollectionsSource('musify');
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [saavn, musify]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab(initialQuery: 'first'))),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tester.pump();
    for (final source in [saavn, musify]) {
      source.pending['first']!.complete(const []);
    }
    await settle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Saavn'));
    await settle();
    await tester.enterText(find.byType(EditableText), 'second');
    await settle();
    expect(saavn.pending.keys, contains('second'));
    expect(musify.pending.keys, isNot(contains('second')));
    saavn.pending['second']!.complete(const []);
    await settle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await settle();
    expect(musify.pending.keys, contains('second'));
    musify.pending['second']!.complete(const []);
    await settle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a kind’s chip asks for that kind, Podcasts for no music at all', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-kinds');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    // Wide enough for every chip to be there at once.
    tester.view
      ..physicalSize = const Size(4000, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final source = _Counting();
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': true, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [source]),
        Provider<PodcastSource>.value(value: _NoShows()),
        ChangeNotifierProvider.value(value: PodcastLibrary(File('${directory.path}/podcasts.json'))),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab(initialQuery: 'first'))),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> type(String q, String chip) async {
      final found = find.widgetWithText(ChoiceChip, chip);
      await tester.ensureVisible(found);
      await tester.tap(found);
      await settle();
      source.asked.clear();
      await tester.enterText(find.byType(EditableText), q);
      await settle();
    }

    await settle();
    await type('second', 'Songs');
    expect(source.asked, ['songs:second']);
    await type('third', 'Albums');
    expect(source.asked, ['albums:third']);
    await type('fourth', 'Playlists');
    expect(source.asked, ['playlists:fourth']);
    await type('fifth', 'Podcasts');
    expect(source.asked, isEmpty);
    // All then asks for everything.
    await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'All'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await settle();
    expect(source.asked.toSet(), {'songs:fifth', 'albums:fifth', 'artists:fifth', 'playlists:fifth'});
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('switching off the chosen chip’s source or Podcasts goes back to All', (tester) async {
    final directory = Directory.systemTemp.createTempSync('arion-search-off');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    tester.view
      ..physicalSize = const Size(4000, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final source = _Counting();
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': true, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        Provider<List<OnlineSource>>.value(value: [source]),
        Provider<PodcastSource>.value(value: _NoShows()),
        ChangeNotifierProvider.value(value: PodcastLibrary(File('${directory.path}/podcasts.json'))),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab(initialQuery: 'off-first'))),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    // Searches are kept between tests, so these words are this one's own.
    await settle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Podcasts'));
    await settle();
    settings.podcasts = false;
    await settle();
    source.asked.clear();
    await tester.enterText(find.byType(EditableText), 'off-second');
    await settle();
    expect(source.asked, contains('songs:off-second'));
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All')).selected, isTrue);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Saavn'));
    await settle();
    settings.setSourceEnabled('saavn', false);
    source.asked.clear();
    await settle();
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All')).selected, isTrue);
    expect(source.asked, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}

class _Counting extends _CollectionsSource {
  _Counting() : super('saavn');
  final asked = <String>[];
  Future<List<OnlineResult>> _ask(String kind, String query) async {
    asked.add('$kind:$query');
    return const [];
  }

  @override
  Future<List<OnlineResult>> search(String query) => _ask('songs', query);
  @override
  Future<List<OnlineResult>> searchAlbums(String query) => _ask('albums', query);
  @override
  Future<List<OnlineResult>> searchArtists(String query) => _ask('artists', query);
  @override
  Future<List<OnlineResult>> searchPlaylists(String query) => _ask('playlists', query);
}

class _NoShows extends PodcastSource {
  @override
  Future<List<PodcastShow>> search(String query) async => const [];
}
