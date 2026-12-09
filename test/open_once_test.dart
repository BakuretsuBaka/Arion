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

  test('the same artist has one key however it is written', () {
    expect(artistPageKey('AC/DC'), artistPageKey('ac dc'));
    expect(artistPageKey('Björk'), isNot(artistPageKey('Bjork')));
  });
}
