import 'dart:async';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/core/track_query.dart';
import 'package:arion/services/library.dart';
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
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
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

      SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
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
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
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
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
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
}
