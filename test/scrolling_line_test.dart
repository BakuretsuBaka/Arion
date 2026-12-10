import 'package:arion/ui/widgets/scrolling_line.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<double Function()> show(WidgetTester tester, String text) async {
    await tester.pumpWidget(MaterialApp(
      home: Center(child: SizedBox(width: 100, child: ScrollingLine(child: Text(text, maxLines: 1)))),
    ));
    await tester.pump();
    return () => tester.getTopLeft(find.text(text)).dx;
  }

  testWidgets('a long line rolls to its end and back', (tester) async {
    final left = await show(tester, 'Grand Theft Auto VI: The Official Album');
    final start = left();
    await tester.pump(ScrollingLine.pause);
    await tester.pump(const Duration(seconds: 1));
    expect(left(), lessThan(start - 20));
    await tester.pumpAndSettle();
    await tester.pump(ScrollingLine.pause);
    await tester.pumpAndSettle();
    expect(left(), start);
  });

  testWidgets('a short line stays put', (tester) async {
    final left = await show(tester, 'Ok');
    final start = left();
    await tester.pump(ScrollingLine.pause);
    await tester.pump(const Duration(seconds: 1));
    expect(left(), start);
  });
}
