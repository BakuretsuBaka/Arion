import 'package:arion/core/track.dart';
import 'package:arion/ui/widgets/song_selection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track t(String id) => Track(id: id, title: id, artist: 'Band', origin: TrackOrigin.saavn);
  final songs = [for (final id in ['a', 'b', 'c', 'd', 'e']) t(id)];
  Selection fresh() => Selection()..tracks = songs;
  List<String> chosen(Selection s) => [for (final x in s.chosen) x.id];

  test('a plain click plays and lets go of what was picked', () {
    final s = fresh();
    expect(s.click(songs[0], toggle: true, range: false), isTrue);
    expect(s.click(songs[1], toggle: false, range: false), isFalse);
    expect(s.isEmpty, isTrue);
  });

  test('⌘-click adds and removes; Shift-click takes a run, either way round', () {
    final s = fresh();
    s.click(songs[3], toggle: true, range: false);
    s.click(songs[1], toggle: false, range: true);
    expect(chosen(s), ['b', 'c', 'd']);
    s.click(songs[2], toggle: true, range: false);
    expect(chosen(s), ['b', 'd']);
    s.click(songs[4], toggle: false, range: true);
    expect(chosen(s), ['c', 'd', 'e']);
  });

  testWidgets('a click anywhere but on a song lets go of them; a drag or a menu doesn’t', (tester) async {
    late Selection selection;
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Row(children: [
      // The sidebar, outside the list.
      const SizedBox(width: 100, height: 400, child: Text('side')),
      SizedBox(width: 300, child: SongSelection(tracks: songs, child: Column(children: [
        Builder(builder: (context) {
          page = context;
          selection = SongSelection.maybeOf(context)!;
          return const SelectableRow(child: SizedBox(height: 50, width: 300, child: Text('row')));
        }),
        const SizedBox(height: 300, width: 300),
      ]))),
    ]))));
    const blank = Offset(250, 200);
    Future<void> pick() async {
      selection.click(songs[0], toggle: true, range: false);
      await tester.pump();
    }

    Future<void> click(Offset at, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
      await tester.tapAt(at, kind: kind);
      await tester.pumpAndSettle();
    }

    await pick();
    await click(tester.getCenter(find.text('row')));
    expect(selection.isEmpty, isFalse);
    // Scrolling by dragging, or a finger, is no click elsewhere.
    await tester.dragFrom(blank, const Offset(0, 80), kind: PointerDeviceKind.mouse);
    await click(blank, kind: PointerDeviceKind.touch);
    expect(selection.isEmpty, isFalse);
    await click(blank);
    expect(selection.isEmpty, isTrue);

    await pick();
    await click(tester.getCenter(find.text('side')));
    expect(selection.isEmpty, isTrue);

    await pick();
    showDialog<void>(context: page, builder: (_) => const AlertDialog(title: Text('menu')));
    await tester.pumpAndSettle();
    await click(tester.getCenter(find.text('menu')));
    expect(selection.isEmpty, isFalse);
  });
}
