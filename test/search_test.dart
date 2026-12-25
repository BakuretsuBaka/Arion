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

void main() {
  testWidgets('clearing the box just after typing searches nothing, and typing outlasts a search run again', (tester) async {
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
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
    SharedPreferences.setMockInitialValues({'podcasts': false, 'smartPlaylists': false});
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
      'podcasts': false,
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
