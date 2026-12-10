import 'package:arion/ui/widgets/artist_links.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a name can be clicked with a mouse resting on it', (tester) async {
    final taps = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Align(alignment: Alignment.topLeft, child: ArtistLinks(artists: 'ZillaKami, SosMula', style: const TextStyle(fontSize: 20), onTap: taps.add))),
    ));
    bool underlined(String name) {
      var found = false;
      tester.widget<RichText>(find.byType(RichText).first).text.visitChildren((span) {
        if (span is TextSpan && span.text == name) found = span.style?.decoration == TextDecoration.underline;
        return true;
      });
      return found;
    }

    final at = tester.getTopLeft(find.byType(RichText).first) + const Offset(30, 10);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(at);
    // Settles: it used to redraw on every frame, which lost the click.
    await tester.pumpAndSettle();
    expect(underlined('ZillaKami'), isTrue);
    await mouse.down(at);
    await tester.pump(const Duration(milliseconds: 80));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(taps, ['ZillaKami']);
    await mouse.moveTo(const Offset(500, 500));
    await tester.pumpAndSettle();
    expect(underlined('ZillaKami'), isFalse);
  });
}
