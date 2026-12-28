import 'package:arion/ui/widgets/swipe_to_queue.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late int queued, taps;
  late List<Object?> buzzes;

  Future<void> show(WidgetTester tester) async {
    queued = taps = 0;
    buzzes = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') buzzes.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 400,
            child: ListView(children: [
              SwipeToQueue(
                onQueue: () => queued++,
                child: ListTile(title: const Text('song'), onTap: () => taps++),
              ),
              const SizedBox(height: 2000),
            ]),
          ),
        ),
      ),
    ));
  }

  final icon = find.byIcon(Icons.queue_music_rounded);
  double left(WidgetTester tester) => tester.getTopLeft(find.byType(ListTile)).dx;

  /// A finger that is past the distance at which a drag begins.
  Future<TestGesture> grab(WidgetTester tester) async {
    final finger = await tester.startGesture(tester.getCenter(find.text('song')));
    await finger.moveBy(const Offset(20, 0));
    await tester.pump();
    return finger;
  }

  testWidgets('far enough: one buzz, queued on letting go, straight back', (tester) async {
    await show(tester);
    final finger = await grab(tester);
    await finger.moveBy(const Offset(90, 0));
    await tester.pump();
    final before = left(tester);
    expect(before, closeTo(90, 1));
    expect((buzzes.length, queued), (0, 0));
    expect(tester.getCenter(icon).dx, closeTo(before / 2, 1));

    await finger.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(buzzes, ['HapticFeedbackType.mediumImpact']);
    expect(queued, 0);
    // Held back from there on: pulled 140, moved less.
    expect(left(tester), closeTo(128.6, 1));
    // Resting on the edge doesn't buzz again.
    await finger.moveBy(const Offset(-42, 0));
    await finger.moveBy(const Offset(10, 0));
    expect(buzzes, hasLength(1));

    final furthest = left(tester);
    await finger.up();
    expect(queued, 1);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(left(tester), lessThanOrEqualTo(furthest));
    }
    expect(left(tester), 0);
    expect(icon, findsNothing);
    expect((queued, taps), (1, 0));
  });

  testWidgets('not far enough, or taken back: nothing is queued', (tester) async {
    await show(tester);
    var finger = await grab(tester);
    await finger.moveBy(const Offset(60, 0));
    await finger.up();
    await tester.pumpAndSettle();
    expect((queued, buzzes.length, left(tester)), (0, 0, 0));

    finger = await grab(tester);
    await finger.moveBy(const Offset(150, 0));
    await finger.moveBy(const Offset(-120, 0));
    await finger.up();
    await tester.pumpAndSettle();
    expect((queued, buzzes.length, left(tester)), (0, 1, 0));
  });

  testWidgets('swiping left and scrolling leave the row alone; a tap still plays', (tester) async {
    await show(tester);
    await tester.drag(find.text('song'), const Offset(-200, 0));
    await tester.pump();
    expect((left(tester), queued), (0, 0));
    await tester.tap(find.text('song'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    await tester.drag(find.text('song'), const Offset(0, -20));
    await tester.pumpAndSettle();
    expect((left(tester), queued, buzzes.length), (0, 0, 0));
  });
}
