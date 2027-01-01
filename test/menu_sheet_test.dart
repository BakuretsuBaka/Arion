import 'package:arion/ui/widgets/menu_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester tester, int count) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844)
      ..padding = const FakeViewPadding(top: 47, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showMenuSheet<void>(context, header: const ListTile(title: Text('Song')), items: (_) => [for (var i = 0; i < count; i++) ListTile(title: Text('Action $i'))]),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  double top(WidgetTester tester) => tester.getTopLeft(find.byType(BottomSheet)).dy;

  for (final from in ['Song', 'Action 2']) {
    testWidgets('a long menu is pulled up to the top and down again, by “$from”', (tester) async {
      await open(tester, 20);
      final low = top(tester);
      expect(low, closeTo(47 + 797 * 7 / 16, 1));
      // It follows the finger.
      final finger = await tester.startGesture(tester.getCenter(find.text(from)));
      await finger.moveBy(const Offset(0, -30));
      await finger.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(top(tester), lessThan(low - 90));
      await finger.moveBy(const Offset(0, -150));
      await finger.up();
      await tester.pumpAndSettle();
      expect(top(tester), closeTo(47, 1));
      // Then it scrolls, under its heading, to the last entry.
      await tester.drag(find.text('Action 5'), const Offset(0, -900));
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(find.text('Action 19')).dy, lessThan(844 - 34));
      expect(tester.getTopLeft(find.text('Song')).dy, inInclusiveRange(47, 130));
      await tester.fling(find.text('Song'), const Offset(0, 300), 3000);
      await tester.pumpAndSettle();
      if (find.text('Song').evaluate().isNotEmpty) {
        await tester.fling(find.text('Song'), const Offset(0, 300), 3000);
        await tester.pumpAndSettle();
      }
      if (find.text('Song').evaluate().isNotEmpty) {
        await tester.fling(find.text('Song'), const Offset(0, 300), 3000);
        await tester.pumpAndSettle();
      }
      expect(find.text('Song'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a short menu is as tall as what is in it', (tester) async {
    await open(tester, 3);
    final high = top(tester);
    expect(high, greaterThan(500));
    expect(tester.getBottomLeft(find.text('Action 2')).dy, lessThan(844 - 34));
    await tester.drag(find.text('Action 1'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(top(tester), closeTo(high, 1));
    await tester.fling(find.text('Action 1'), const Offset(0, 200), 2000);
    await tester.pumpAndSettle();
    expect(find.text('Song'), findsNothing);
  });
}
