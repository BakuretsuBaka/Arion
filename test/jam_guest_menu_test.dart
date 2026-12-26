import 'package:arion/services/jam.dart';
import 'package:arion/ui/jam_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'jam_test.dart' show FakePlayer;

class _Guest extends JamService {
  _Guest() : super(FakePlayer(), const []);
  final removed = <String>[];
  final moved = <(String, int)>[];

  @override
  void removeSong(JamTrack t) => removed.add(t.id);
  @override
  void moveSong(JamTrack t, int to) => moved.add((t.id, to));
}

JamTrack _song(String id) => JamTrack(id: id, title: 'Song $id', artist: 'A');

void main() {
  testWidgets('a queue menu acts on the song it was opened for, though the queue moved on', (tester) async {
    final jam = _Guest()
      ..role = JamRole.guest
      ..upNext = [_song('a'), _song('b'), _song('c')];
    addTearDown(jam.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<JamService>.value(value: jam, child: const MaterialApp(home: JamPage())));
    Future<void> pick(String action) async {
      jam.upNext = [_song('a'), _song('b'), _song('c')];
      jam.notifyListeners();
      await tester.pump();
      await tester.tap(find.byTooltip('More').at(1));
      await tester.pumpAndSettle();
      // The first song starts while the menu is open.
      jam.upNext = [_song('b'), _song('c')];
      jam.notifyListeners();
      await tester.pump();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await pick('Remove');
    expect(jam.removed, ['b']);
    await pick('Move down');
    expect(jam.moved, [('b', 1)]);
  });
}
