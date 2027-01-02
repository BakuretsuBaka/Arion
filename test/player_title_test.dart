import 'package:arion/ui/now_playing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a word too long for its line shrinks rather than breaks', (tester) async {
    Future<double> sizeOf(String title, double width) async {
      await tester.pumpWidget(MaterialApp(home: Center(child: SizedBox(width: width,
          child: PlayerTitle(title, style: const TextStyle(fontSize: 24))))));
      return tester.widget<Text>(find.text(title)).style!.fontSize!;
    }

    // The test font is as wide as it is tall: 24 a letter.
    expect(await sizeOf('abcdefghij', 300), 24);
    expect(await sizeOf('abcdefghij', 220), lessThan(22));
    // Words that break between each other need no smaller type.
    expect(await sizeOf('abcd efgh ijkl', 220), 24);
    // Far too long: broken, as before, not unreadably small.
    expect(await sizeOf('abcdefghij' * 3, 220), 18);
  });
}
