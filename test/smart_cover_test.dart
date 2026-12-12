import 'package:arion/ui/smart_playlists.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a cover whose picture will not load is never blank and tries again, a few times', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SmartCover(name: 'On Repeat', art: 'assets/not_there.jpg', size: 100, radius: 6))));
    expect(find.text('On\nRepeat'), findsOneWidget);
    expect(find.byType(DecoratedBox), findsWidgets);
    final keys = <Object?>{tester.widget<Image>(find.byType(Image)).key};
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      keys.add(tester.widget<Image>(find.byType(Image)).key);
    }
    // Four more tries after the first, then it leaves it be.
    expect(keys.length, 5);
    expect(tester.takeException(), isNull);
    expect(find.text('On\nRepeat'), findsOneWidget);
  });

  testWidgets('a picture that loads is shown', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SmartCover(name: 'On Repeat', art: 'assets/on_repeat.jpg', size: 100, radius: 6))));
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
    expect(find.byType(Image), findsOneWidget);
  });
}
