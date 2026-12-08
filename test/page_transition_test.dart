import 'package:arion/main.dart' show QuickPageTransitions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('pages open and close in a quarter second, not 450 ms', (tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      theme: ThemeData(
        platform: TargetPlatform.android,
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: QuickPageTransitions(Duration(milliseconds: 250)),
        }),
      ),
      home: const Text('library'),
    ));
    final route = MaterialPageRoute<void>(builder: (_) => const Text('playlist'));
    key.currentState!.push(route);
    await tester.pump();
    expect(route.transitionDuration, const Duration(milliseconds: 250));
    expect(route.reverseTransitionDuration, const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 260));
    expect(tester.hasRunningAnimations, isFalse);
    key.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.text('playlist'), findsNothing);
  });
}
