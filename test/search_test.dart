import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/library.dart';
import 'package:arion/core/track.dart';
import 'dart:io';
import 'package:arion/services/settings.dart';
import 'package:arion/sources/hifi.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

class _EmptySaavn extends OnlineSource {
  @override
  String get id => 'saavn';
  @override
  String get name => 'Saavn';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => [];
}

class _Listening extends _EmptySaavn {
  final asked = <String>[];
  @override
  Future<List<OnlineResult>> search(String query) async {
    asked.add(query);
    return [];
  }
}

/// One song for any search, named after the search and the source.
class _Songs extends OnlineSource {
  _Songs(this.origin);
  final TrackOrigin origin;
  final asked = <String>[];
  @override
  String get id => origin.name;
  @override
  String get name => origin.name;
  @override
  String get description => '';
  @override
  IconData get icon => Icons.album;
  @override
  Future<List<OnlineResult>> search(String query) async {
    asked.add(query);
    final track = Track(id: '$id:$query', title: '$query $id', artist: 'x', origin: origin, uri: 'https://a.invalid/$id');
    return [OnlineResult(title: track.title, subtitle: 'x', kind: ResultKind.track, track: track)];
  }
}

class _Idle extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get playing => false;
  @override
  bool get offlineMode => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('clearing the box just after typing searches nothing, and typing outlasts a search run again', (tester) async {
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final source = _Listening();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    await tester.enterText(find.byType(EditableText), 'gone');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(source.asked, isEmpty);

    await tester.enterText(find.byType(EditableText), 'first');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'second');
    await tester.pump(const Duration(milliseconds: 100));
    settings.setSourceEnabled('youtube', !settings.sourceEnabled('youtube'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(source.asked.last, 'second');
  });

  testWidgets('disabling the selected source returns search to All', (tester) async {
    SharedPreferences.setMockInitialValues({'searchChips': 'sources', 'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [_EmptySaavn()]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));
    await tester.enterText(find.byType(EditableText), 'anything');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Saavn'));
    await tester.pumpAndSettle();
    expect(find.text('No results on this source'), findsOneWidget);

    settings.setSourceEnabled('saavn', false);
    await tester.pumpAndSettle();
    final all = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All'));
    expect(all.selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the HiFi chip searches HiFi when All omits it', (tester) async {
    SharedPreferences.setMockInitialValues({
      'searchChips': 'sources', 'podcasts': false,
      'sourceOrder': ['hifi'],
      'notInAllSearch': ['hifi'],
    });
    final settings = SettingsService(await SharedPreferences.getInstance());
    final requests = <Uri>[];
    final hifi = HifiSource(
      mirrors: const ['https://hifi.example'],
      fetch: (uri) async {
        requests.add(uri);
        return '{"data":{"items":[]}}';
      },
    );
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [hifi]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab())),
    ));

    await tester.enterText(find.byType(EditableText), 'hifi fixture');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);

    final chip = find.widgetWithText(ChoiceChip, 'HiFi');
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
    expect(requests.map((uri) => uri.queryParameters['s']), contains('hifi fixture'));
    expect(find.text('No results on this source'), findsOneWidget);
  });

  test('every source has a chip in both kinds of chips', () {
    final grouped = [for (final ids in searchGroups.values) ...ids];
    expect(grouped.toSet().length, grouped.length);
    final sources = {
      for (final f in SearchFilter.values)
        if (!searchGroups.containsKey(f) && !const ['all', 'songs', 'albums', 'playlists', 'podcasts', 'archive'].contains(f.name)) f.name,
    };
    expect(grouped.toSet(), sources);
  });

  testWidgets('grouped chips ask and show the sources of their group that are on', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 2000);
    addTearDown(tester.view.reset);
    final directory = Directory.systemTemp.createTempSync('arion-search-groups');
    addTearDown(() => directory.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: directory)))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false, 'disabledSources': ['khinsider', 'zophar', 'audius'], 'notInAllSearch': ['bandcamp']});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final sources = {
      for (final o in [TrackOrigin.saavn, TrackOrigin.mailru, TrackOrigin.soundcloud, TrackOrigin.bandcamp, TrackOrigin.audius]) o.name: _Songs(o),
    };
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider<PlayerService>.value(value: _Idle()),
        ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
        Provider<List<OnlineSource>>.value(value: [...sources.values]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab(initialQuery: 'grouped'))),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
    }

    List<String> chips() => [for (final c in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) (c.label as Text).data!];
    Future<void> tap(String chip) async {
      await tester.tap(find.widgetWithText(ChoiceChip, chip));
      await settle();
    }

    await settle();
    // No games: both their sources are off.
    expect(chips(), ['All', 'Catalog', 'Independent', 'Archive']);
    expect(sources['bandcamp']!.asked, isEmpty);

    // The one left out of the main search is asked now, and none twice.
    await tap('Independent');
    expect(sources['soundcloud']!.asked, ['grouped']);
    expect(sources['bandcamp']!.asked, ['grouped']);
    expect(find.text('grouped soundcloud'), findsOneWidget);
    expect(find.text('grouped bandcamp'), findsOneWidget);
    expect(find.text('grouped saavn'), findsNothing);

    // A new search asks only the group.
    await tester.enterText(find.byType(EditableText), 'second');
    await settle();
    expect(sources['bandcamp']!.asked, ['grouped', 'second']);
    expect(sources['saavn']!.asked, ['grouped']);
    expect(sources['audius']!.asked, isEmpty);
    await tap('Catalog');
    expect(find.text('second saavn'), findsOneWidget);
    expect(find.text('second mailru'), findsOneWidget);
    expect(find.text('second soundcloud'), findsNothing);

    // "See all" shows where you are, and All leads back.
    await tap('All');
    await tester.tap(find.text('See all').first);
    await settle();
    expect(chips(), ['All', 'Songs', 'Catalog', 'Independent', 'Archive']);
    await tap('All');
    expect(chips(), ['All', 'Catalog', 'Independent', 'Archive']);

    // Switched to a chip for every source while a group is open.
    await tap('Catalog');
    settings.searchChips = 'sources';
    await settle();
    expect(chips(), containsAll(['Songs', 'Albums', 'Playlists', 'Saavn', 'Bandcamp']));
    expect(chips(), isNot(contains('Catalog')));
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All')).selected, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  test('interleave mixes sources evenly', () {
    expect(interleave([
      ['s1', 's2', 's3'],
      ['m1'],
      ['a1', 'a2'],
    ]), ['s1', 'm1', 'a1', 's2', 'a2', 's3']);
  });

  test('relevance puts the searched artist above loose matches', () {
    final songs = [('Starboy', 'The Weeknd'), ('Get Lucky', 'Daft Punk'), ('Daft Punk', 'Pentatonix'), ('Around the World', 'Daft Punk')];
    final ranked = rank('daft punk', songs, (s) => s);
    expect(ranked.first, ('Daft Punk', 'Pentatonix')); // exact title
    expect(ranked.sublist(1, 3), [('Get Lucky', 'Daft Punk'), ('Around the World', 'Daft Punk')]);
    expect(ranked.last, ('Starboy', 'The Weeknd'));
    expect(relevance('daft punk', 'Daft Punk', ''), 100);
  });

  test('a catalog ranks a bit above uploads', () {
    final songs = [
      ('Loser (Beck)', 'witold bolik', false),
      ('Loser (Beck)', 'Richard Cheese', true),
      ('Loser', 'Beck', true),
      ('Loser Beck', 'someone', false),
      ('Something else about a loser', 'Nobody', true),
    ];
    final ranked = rank('loser beck', songs, (s) => (s.$1, s.$2), catalog: (s) => s.$3);
    expect([for (final s in ranked) s.$2], ['Beck', 'Richard Cheese', 'witold bolik', 'someone', 'Nobody']);
  });
}
