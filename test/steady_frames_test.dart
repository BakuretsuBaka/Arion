import 'package:arion/services/steady_frames.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Moves on a little each time it is read.
class _Clock implements Stopwatch {
  Duration at = Duration.zero;
  Duration step = Duration.zero;
  int reads = 0;
  @override
  bool isRunning = false;
  @override
  Duration get elapsed {
    reads++;
    return at += step;
  }

  @override
  void start() => isRunning = true;
  @override
  void stop() => isRunning = false;
  @override
  void reset() => at = Duration.zero;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Clock touch, frame;
  var rate = 60.0;
  late SteadyFrames frames;
  setUp(() {
    touch = _Clock();
    frame = _Clock()..step = const Duration(milliseconds: 1);
    rate = 60;
    frames = SteadyFrames(refreshRate: () => rate, sinceTouch: touch, sinceFrame: frame);
  });

  /// How often the frame's clock was looked at: not at all when nothing is added.
  int draw({Duration took = Duration.zero}) {
    frames.frameBegan();
    frame
      ..at = took
      ..reads = 0;
    frames.frameDrawn();
    return frame.reads;
  }

  test('fills a light frame after a touch, up to its limit', () {
    frames.touched();
    expect(draw(), 6);
    expect(frame.at, SteadyFrames.fill);
  });

  test('adds nothing to a frame that took long by itself', () {
    frames.touched();
    expect(draw(took: const Duration(milliseconds: 9)), 1);
  });

  test('rests without a touch, and once the last one is a while ago', () {
    expect(draw(), 0);
    frames.touched();
    touch.at = SteadyFrames.afterTouch + const Duration(milliseconds: 1);
    expect(draw(), 0);
    expect(touch.isRunning, isFalse);
    frames.touched();
    expect(draw(), 6);
  });

  test('leaves 120 Hz screens alone', () {
    rate = 120;
    frames.touched();
    expect(draw(), 0);
  });

  test('Flutter still gets the start of each frame', () {
    final times = <Duration>[];
    frames.timed(times.add)(const Duration(seconds: 5));
    expect(times, [const Duration(seconds: 5)]);
    expect(frame.isRunning, isTrue);
  });

  testWidgets('follows real touches while the page scrolls', (tester) async {
    frames.listen();
    await tester.pumpWidget(MaterialApp(home: ListView(children: const [SizedBox(height: 5000)])));
    expect(touch.isRunning, isFalse);
    await tester.fling(find.byType(ListView), const Offset(0, -300), 1000);
    expect(touch.isRunning, isTrue);
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels, greaterThan(300));
  });
}
