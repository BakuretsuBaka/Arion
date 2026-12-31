import 'package:arion/ui/widgets/open_once.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('keeps one copy of a page, so Back never repeats it', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: key, home: const Text('home')));
    final nav = key.currentState!;
    Future<void> open(String page) async {
      openOnce(nav, page, (_) => Scaffold(body: Text(page)));
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      nav.pop();
      await tester.pumpAndSettle();
    }

    await open('artist');
    await open('artist');
    await open('album');
    await open('artist');
    expect(find.text('artist'), findsOneWidget);
    await back();
    expect(find.text('album'), findsOneWidget);
    await back();
    expect(find.text('home'), findsOneWidget);
    // A closed page opens again.
    await open('artist');
    expect(find.text('artist'), findsOneWidget);
  });

  testWidgets('each history keeps one copy of its own', (tester) async {
    final keys = [GlobalKey<NavigatorState>(), GlobalKey<NavigatorState>()];
    await tester.pumpWidget(MaterialApp(home: Column(children: [
      for (final (i, key) in keys.indexed)
        Expanded(child: Navigator(key: key, onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => Text('home $i')))),
    ])));
    Future<void> open(int tab, String page) async {
      openOnce(keys[tab].currentState!, page, (_) => Scaffold(body: Text('$page $tab')));
      await tester.pumpAndSettle();
    }

    await open(0, 'album');
    await open(1, 'album');
    await open(0, 'other');
    await open(0, 'album');
    for (final expected in ['other 0', 'home 0']) {
      keys[0].currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
    }
    expect(find.text('album 1'), findsOneWidget);
  });

  test('the same artist has one key however it is written', () {
    expect(artistPageKey('AC/DC'), artistPageKey('ac dc'));
    expect(artistPageKey('Björk'), isNot(artistPageKey('Bjork')));
  });
}
