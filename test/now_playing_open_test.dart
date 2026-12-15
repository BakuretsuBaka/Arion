import 'package:arion/ui/now_playing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Now Playing opens once, so one close leaves it', (tester) async {
    final key = GlobalKey<NavigatorState>();
    Route<void> page() => MaterialPageRoute(builder: (_) => const Text('now playing'));
    await tester.pumpWidget(MaterialApp(navigatorKey: key, home: const Text('home')));
    final nav = key.currentState!;

    // Two quick taps, the second while the page is still sliding in.
    NowPlayingPage.open(nav, route: page);
    await tester.pump(const Duration(milliseconds: 50));
    NowPlayingPage.open(nav, route: page);
    await tester.pumpAndSettle();
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('now playing'), findsNothing);
    expect(find.text('home'), findsOneWidget);

    // From a page opened on top of it: back to it, not a second copy.
    NowPlayingPage.open(nav, route: page);
    await tester.pumpAndSettle();
    nav.push(MaterialPageRoute<void>(builder: (_) => const Text('artist')));
    await tester.pumpAndSettle();
    NowPlayingPage.open(nav, route: page);
    await tester.pumpAndSettle();
    expect(find.text('now playing'), findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);

    // And it opens again afterwards.
    NowPlayingPage.open(nav, route: page);
    await tester.pumpAndSettle();
    expect(find.text('now playing'), findsOneWidget);
  });
}
