import 'package:arion/sources/source.dart';
import 'package:arion/ui/artist_about.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [390.0, 1200.0]) {
    testWidgets('a band member with a page opens it, one without does not, at ${width.round()} wide', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.reset);
      final page = OnlineResult(title: 'Linked Member', subtitle: 'Artist', kind: ResultKind.artist, collectionId: '/artist/linked-1');
      final opened = <OnlineResult>[];
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
        onPressed: () => showBandMembers(context, 'Made Up', [
          (group: 'Members', name: 'Linked Member', years: 'since 2005', picture: null, artist: page),
          (group: 'Members', name: 'Other Member', years: '', picture: null, artist: null),
        ], onOpen: opened.add),
        child: const Text('open'),
      )))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      Offset row(String name) => tester.getTopLeft(find.widgetWithText(ListTile, name));
      final first = row('Linked Member'), second = row('Other Member');
      // Side by side only where there is room.
      expect(first.dy == second.dy, width > 560);
      await tester.tap(find.text('Other Member'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.text('Made Up'), findsOneWidget);
      await tester.tap(find.text('Linked Member'));
      await tester.pumpAndSettle();
      expect(opened, [page]);
      expect(find.text('Made Up'), findsNothing);
    });
  }
}
