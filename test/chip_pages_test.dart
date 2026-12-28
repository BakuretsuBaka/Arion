import 'package:arion/ui/widgets/chip_pages.dart';
import 'package:arion/ui/widgets/swipe_to_queue.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final chips = [for (var i = 0; i < 12; i++) (i, 'C $i')];
  late int queued, taps;
  late StateSetter set;
  var selected = 1, enabled = true;

  Future<void> show(WidgetTester tester, {int at = 1}) async {
    selected = at;
    enabled = true;
    queued = taps = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          set = setState;
          void select(int v) => setState(() => selected = v);
          return Column(children: [
            SizedBox(height: 52, child: ChipRow(chips: chips, selected: selected, onSelected: select)),
            Expanded(
              child: SwipeChips(
                chips: chips,
                selected: selected,
                onSelected: select,
                enabled: enabled,
                child: ListView(children: [
                  ListTile(title: const Text('row'), onTap: () => taps++),
                  SwipeToQueue(onQueue: () => queued++, child: const ListTile(title: Text('song'))),
                  SizedBox(
                    height: 100,
                    child: ListView(scrollDirection: Axis.horizontal, children: const [SizedBox(width: 300, child: Text('shelf')), SizedBox(width: 2000)]),
                  ),
                  const SizedBox(height: 2000),
                ]),
              ),
            ),
          ]);
        }),
      ),
    ));
  }

  /// Drags in small steps, as a finger does.
  Future<void> swipe(WidgetTester tester, String from, Offset by, {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
    final finger = await tester.startGesture(tester.getCenter(find.text(from)), kind: kind);
    for (var i = 1; i <= 20; i++) {
      await finger.moveBy(by / 20, timeStamp: Duration(milliseconds: 16 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.up(timeStamp: const Duration(milliseconds: 340));
    await tester.pumpAndSettle();
  }

  double left(WidgetTester tester) => tester.getTopLeft(find.byType(ListTile).first).dx;

  testWidgets('a long swipe moves one chip on or back', (tester) async {
    await show(tester);
    await swipe(tester, 'row', const Offset(-190, 0));
    expect((selected, left(tester)), (2, 0));
    await swipe(tester, 'row', const Offset(190, 0));
    await swipe(tester, 'row', const Offset(190, 20));
    expect((selected, left(tester), taps), (0, 0, 0));
  });

  testWidgets('short, quick or slanted ones, scrolling and taps don’t', (tester) async {
    await show(tester);
    await swipe(tester, 'row', const Offset(-130, 0));
    await tester.fling(find.text('row'), const Offset(-120, 0), 4000);
    await tester.pumpAndSettle();
    await swipe(tester, 'row', const Offset(-200, 120));
    expect((selected, left(tester)), (1, 0));
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    await swipe(tester, 'row', const Offset(-20, -40));
    expect(selected, 1);
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    await tester.tap(find.text('row'));
    expect((selected, taps), (1, 1));
    await swipe(tester, 'row', const Offset(-300, 0), kind: PointerDeviceKind.mouse);
    expect(selected, 1);
  });

  testWidgets('taken back before letting go: nothing changes', (tester) async {
    await show(tester);
    final finger = await tester.startGesture(tester.getCenter(find.text('row')));
    for (final by in [-60.0, -100.0, -60.0, 90.0, 60.0]) {
      await finger.moveBy(Offset(by, 0));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await finger.up();
    await tester.pumpAndSettle();
    expect((selected, left(tester)), (1, 0));
  });

  testWidgets('no chip on that side, or switched off: the page stays', (tester) async {
    await show(tester, at: 0);
    await swipe(tester, 'row', const Offset(190, 0));
    expect((selected, left(tester)), (0, 0));
    set(() => enabled = false);
    await tester.pump();
    await swipe(tester, 'row', const Offset(-190, 0));
    expect(selected, 0);
  });

  testWidgets('a song swiped right is queued, swiped left it is the next chip; shelves scroll', (tester) async {
    await show(tester);
    await swipe(tester, 'song', const Offset(190, 0));
    expect((selected, queued), (1, 1));
    await swipe(tester, 'shelf', const Offset(-140, 0));
    await swipe(tester, 'shelf', const Offset(300, 0));
    expect(selected, 1);
    await swipe(tester, 'song', const Offset(-190, 0));
    expect((selected, queued), (2, 1));
  });

  testWidgets('the chip swiped to comes into view', (tester) async {
    await show(tester);
    for (var i = 0; i < 8; i++) {
      await swipe(tester, 'row', const Offset(-190, 0));
    }
    expect(selected, 9);
    final chip = tester.getRect(find.text('C 9'));
    expect(chip.left, greaterThan(0));
    expect(chip.right, lessThan(390));
    // And back again.
    for (var i = 0; i < 8; i++) {
      await swipe(tester, 'row', const Offset(190, 0));
    }
    expect(selected, 1);
    expect(tester.getRect(find.text('C 1')).left, greaterThanOrEqualTo(0));
    // One already in view is chosen without moving the row.
    double row() => tester.state<ScrollableState>(find.descendant(of: find.byType(ChipRow<int>), matching: find.byType(Scrollable))).position.pixels;
    final before = row();
    await tester.tap(find.text('C 2'));
    await tester.pumpAndSettle();
    expect((selected, row()), (2, before));
  });
}
