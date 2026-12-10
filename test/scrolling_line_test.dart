import 'package:arion/ui/widgets/scrolling_line.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<double Function()> show(WidgetTester tester, String text) async {
    await tester.pumpWidget(MaterialApp(
      home: Center(child: SizedBox(width: 100, child: ScrollingLine(child: Text(text, maxLines: 1)))),
    ));
    await tester.pump();
    await tester.pump();
    return () => tester.getTopLeft(find.text(text).first).dx;
  }

  testWidgets('a long line loops round to its start', (tester) async {
    const text = 'Grand Theft Auto VI: The Official Album';
    final left = await show(tester, text);
    final start = left();
    expect(find.text(text), findsNWidgets(2));
    await tester.pump(ScrollingLine.pause);
    await tester.pump(const Duration(seconds: 1));
    expect(left(), lessThan(start - 20));
    // It only ever moves left, then starts over without a jump to see.
    final earlier = left();
    await tester.pump(const Duration(seconds: 1));
    expect(left(), lessThan(earlier));
    await tester.pumpAndSettle();
    expect(left(), start);
  });

  testWidgets('a short line stays put, once', (tester) async {
    final left = await show(tester, 'Ok');
    final start = left();
    expect(find.text('Ok'), findsOneWidget);
    await tester.pump(ScrollingLine.pause);
    await tester.pump(const Duration(seconds: 1));
    expect(left(), start);
  });

  testWidgets('what scrolls can still be tapped while it moves', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 100,
          child: ScrollingLine(
            child: GestureDetector(onTap: () => taps++, child: const Text('A very long album name that has to scroll', maxLines: 1)),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(ScrollingLine.pause);
    await tester.pump(const Duration(seconds: 1));
    final position = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    expect(position.pixels, greaterThan(0));
    await tester.tapAt(tester.getCenter(find.byType(ScrollingLine)));
    expect(taps, 1);
    await tester.pumpWidget(const SizedBox());
  });
}
