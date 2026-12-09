import 'package:arion/ui/widgets/open_once.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('knows the page on top without closing anything', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: key, home: const Text('home')));
    final nav = key.currentState!;
    expect(isOnTop(nav, 'artist:a'), isFalse);
    nav.push(MaterialPageRoute<void>(settings: const RouteSettings(name: 'artist:a'), builder: (_) => const Text('a')));
    await tester.pumpAndSettle();
    expect(isOnTop(nav, 'artist:a'), isTrue);
    expect(isOnTop(nav, 'artist:b'), isFalse);
    expect(find.text('a'), findsOneWidget);
  });
}
