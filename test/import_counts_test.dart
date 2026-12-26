import 'package:arion/services/playlist_import.dart';
import 'package:arion/core/track.dart';
import 'package:arion/ui/widgets/swimming_dolphin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a count stands under each of the dolphin’s pools', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: MediaQuery(data: MediaQueryData(disableAnimations: true), child: Scaffold(body: SwimmingDolphin(from: '40', to: '2')))));
    final left = tester.getCenter(find.text('40')), right = tester.getCenter(find.text('2'));
    final dolphin = tester.getRect(find.byType(SwimmingDolphin));
    expect(left.dy, right.dy);
    expect(left.dy, greaterThan(dolphin.top + 140));
    expect(left.dx, lessThan(dolphin.center.dx));
    expect(left.dx + right.dx, closeTo(dolphin.center.dx * 2, 1));
  });

  test('each song found is told as it is found', () async {
    final found = <String>[];
    final songs = [const ImportedSong('Ferry', 'Paper Ferries'), const ImportedSong('Harbour', 'Paper Ferries')];
    await PlaylistImport.match(songs, const [],
        findInLibrary: (title, artist, duration) => title == 'Ferry' ? Track(id: 'local:ferry', title: title, origin: TrackOrigin.local, uri: '/a.mp3') : null,
        onFound: (t) => found.add(t.id));
    expect(found, ['local:ferry']);
  });
}
