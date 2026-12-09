import 'package:arion/ui/widgets/when_settled.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the first page of an app is settled after one frame', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: WhenSettled(builder: (_, settled) => Text('$settled')),
      ),
    );
    await tester.pump();
    expect(find.text('true'), findsOneWidget);
  });

  testWidgets('a pushed page is not settled until it has slid in', (
    tester,
  ) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: key, home: const SizedBox()),
    );
    key.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            WhenSettled(builder: (_, settled) => Text('settled: $settled')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('settled: false'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('settled: true'), findsOneWidget);
  });
}
