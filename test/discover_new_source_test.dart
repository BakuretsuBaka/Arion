import 'package:arion/services/settings.dart';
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
  String get description => id;
  @override
  IconData get icon => Icons.album;
  var asked = 0;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<DiscoverShelf>> discover() async {
    asked++;
    return [DiscoverShelf('Shelf of $id', [OnlineResult(title: 'On $id', subtitle: '', kind: ResultKind.collection, collectionId: id)], this)];
  }
}

void main() {
  testWidgets('switching a source on asks only that one; refresh asks all', (tester) async {
    final first = _Source('audius'), second = _Source('bandcamp');
    SharedPreferences.setMockInitialValues({'podcasts': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    settings.setSourceEnabled('bandcamp', false);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        Provider<List<OnlineSource>>.value(value: [first, second]),
      ],
      child: const MaterialApp(home: Scaffold(body: CustomScrollView(slivers: [DiscoverShelves()]))),
    ));
    await tester.pumpAndSettle();
    expect((first.asked, second.asked), (1, 0));
    settings.setSourceEnabled('bandcamp', true);
    await tester.pumpAndSettle();
    expect((first.asked, second.asked), (1, 1));
    expect(find.text('Shelf of audius'), findsOneWidget);
    expect(find.text('Shelf of bandcamp'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pumpAndSettle();
    expect((first.asked, second.asked), (2, 2));
  });
}
