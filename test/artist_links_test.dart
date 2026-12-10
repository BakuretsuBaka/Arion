import 'package:arion/ui/widgets/artist_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<String> names(String s) => [for (final p in creditParts(s)) if (p.isName) p.text];

  test('each credited artist is a name, bands with "&" stay whole', () {
    expect(names('XXXTENTACION, Trippie Redd'), ['XXXTENTACION', 'Trippie Redd']);
    expect(names('A, B & C feat. D'), ['A', 'B', 'C', 'D']);
    expect(names('Tyler, The Creator, Frank Ocean'), ['Tyler, The Creator', 'Frank Ocean']);
    expect(names('Florence & The Machine'), ['Florence & The Machine']);
    expect(names('XXXTENTACION, The Weeknd'), ['XXXTENTACION', 'The Weeknd']);
    expect(creditParts('A & B, C').map((p) => p.text).join(), 'A & B, C');
  });

  testWidgets('clicking a name gives that name', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: ArtistLinks(artists: 'AAAA, BBBB', style: const TextStyle(fontSize: 20), onTap: opened.add),
      ),
    ));
    // The test font draws every character 20 wide.
    final left = tester.getTopLeft(find.byType(ArtistLinks));
    await tester.tapAt(left + const Offset(30, 10));
    await tester.tapAt(left + const Offset(160, 10));
    expect(opened, ['AAAA', 'BBBB']);
  });
}
