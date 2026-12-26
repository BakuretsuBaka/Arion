import 'package:arion/services/settings.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/tabs/discover_shelves.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source extends OnlineSource {
  _Source(this.id);
  @override
  final String id;
  @override
  String get name => id;
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<DiscoverShelf>> discover() async => [
    DiscoverShelf('Shelf of $id', [OnlineResult(title: 'x', subtitle: '', kind: ResultKind.collection, collectionId: '1')], this),
  ];
}

void main() {
  testWidgets('a source switched off or on changes what Discover shows', (tester) async {
    SharedPreferences.setMockInitialValues({'podcasts': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [_Source('one'), _Source('two')]),
        Provider(create: (_) => PodcastSource()),
      ],
      child: const MaterialApp(home: Scaffold(body: CustomScrollView(slivers: [DiscoverShelves()]))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Shelf of one'), findsOneWidget);
    expect(find.text('Shelf of two'), findsOneWidget);

    settings.setSourceEnabled('one', false);
    await tester.pumpAndSettle();
    expect(find.text('Shelf of one'), findsNothing);
    expect(find.text('Shelf of two'), findsOneWidget);

    settings.setSourceEnabled('one', true);
    await tester.pumpAndSettle();
    expect(find.text('Shelf of one'), findsOneWidget);
  });

  testWidgets('a source switched on when none was at first is asked', (tester) async {
    SharedPreferences.setMockInitialValues({'podcasts': false});
    final settings = SettingsService(await SharedPreferences.getInstance())..setSourceEnabled('one', false);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [_Source('one')]),
        Provider(create: (_) => PodcastSource()),
      ],
      child: const MaterialApp(home: Scaffold(body: CustomScrollView(slivers: [DiscoverShelves()]))),
    ));
    await tester.pumpAndSettle();
    settings.setSourceEnabled('one', true);
    await tester.pumpAndSettle();
    expect(find.text('Shelf of one'), findsOneWidget);
  });
}
