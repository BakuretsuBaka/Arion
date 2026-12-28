import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';

/// Keeps scrolling and swiping at full speed on iPhones with a 60 Hz screen.
///
/// Arion's frames take so little work that iOS runs them on its slow cores,
/// which are often busy: every second frame then comes too late
/// (https://github.com/flutter/flutter/issues/190815). Frames that were done
/// early are filled up with work, so iOS uses a fast core.
///
/// Not all the time: only shortly after a touch, as it costs some battery.
/// Not on 120 Hz screens: one was measured to get worse by it.
class SteadyFrames {
  SteadyFrames({required this.refreshRate, Stopwatch? sinceTouch, Stopwatch? sinceFrame})
    : _sinceTouch = sinceTouch ?? Stopwatch(),
      _sinceFrame = sinceFrame ?? Stopwatch();

  /// Long enough for a fling to run out.
  static const afterTouch = Duration(seconds: 3);

  /// Well below the 16.7 ms there are. A frame that took this long by itself
  /// gets nothing added.
  static const fill = Duration(milliseconds: 6);

  final double Function() refreshRate;
  final Stopwatch _sinceTouch;
  final Stopwatch _sinceFrame;
  double _value = 0;

  void install() {
    // First Flutter's own: it doesn't register when there is one already.
    // ignore: invalid_use_of_protected_member
    SchedulerBinding.instance.ensureFrameCallbacksRegistered();
    final dispatcher = SchedulerBinding.instance.platformDispatcher;
    dispatcher.onBeginFrame = timed(dispatcher.onBeginFrame);
    listen();
  }

  void listen() {
    // Comes after the page is drawn and handed over, so it delays nothing.
    SchedulerBinding.instance.addPersistentFrameCallback((_) => frameDrawn());
    GestureBinding.instance.pointerRouter.addGlobalRoute((_) => touched());
  }

  /// Flutter's own start of a frame, with the time taken.
  FrameCallback timed(FrameCallback? begin) => (time) {
    frameBegan();
    begin?.call(time);
  };

  void touched() => _sinceTouch
    ..reset()
    ..start();

  void frameBegan() => _sinceFrame
    ..reset()
    ..start();

  void frameDrawn() {
    if (!_sinceTouch.isRunning || !_sinceFrame.isRunning) return;
    if (_sinceTouch.elapsed > afterTouch) {
      _sinceTouch.stop();
      return;
    }
    if (refreshRate() > 61) return;
    while (_sinceFrame.elapsed < fill) {
      for (var i = 0; i < 1000; i++) {
        _value = math.sqrt(i + _value);
      }
    }
  }
}
