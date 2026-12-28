import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Swipe a song right to add it to the queue, like Spotify: the row follows
/// the finger, and once it is far enough the space it leaves lights up with a
/// small buzz. Letting go then adds the song, and the row springs back.
///
/// Not a Dismissible: that one carries the row off the screen before it comes
/// back, and doesn't show when letting go is enough.
class SwipeToQueue extends StatefulWidget {
  const SwipeToQueue({super.key, required this.onQueue, required this.child});

  /// Only on touch screens: on a laptop, a sideways trackpad scroll would
  /// count as a swipe and queue songs by accident (the menu has Add to queue).
  static bool get available => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

  final VoidCallback onQueue;
  final Widget child;

  /// How far is enough, whatever the row's width.
  static const enough = 100.0;

  @override
  State<SwipeToQueue> createState() => _SwipeToQueueState();
}

class _SwipeToQueueState extends State<SwipeToQueue> with SingleTickerProviderStateMixin {
  /// Where the row is.
  late final _at = AnimationController.unbounded(vsync: this);

  /// How far the finger has pulled: more than the row has moved.
  double _pull = 0;

  /// Letting go now adds the song. Stays set while the row springs back, so
  /// the colour doesn't go out on the way.
  bool _ready = false;

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  /// Where the row is for a [pull]: with the finger until it is enough, then
  /// held back more and more, never twice as far.
  static double _shown(double pull) =>
      pull <= SwipeToQueue.enough ? pull : SwipeToQueue.enough * (2 - SwipeToQueue.enough / pull);

  /// The pull that has the row [at] a place.
  static double _pullFor(double at) =>
      at <= SwipeToQueue.enough ? at : SwipeToQueue.enough / (2 - at / SwipeToQueue.enough);

  void _start(DragStartDetails _) {
    // Also takes hold of a row that is still springing back.
    _at.stop();
    _pull = _pullFor(_at.value);
    if (_ready && _pull < SwipeToQueue.enough) setState(() => _ready = false);
  }

  void _move(double by) {
    _pull = max(0, _pull + by);
    _at.value = _shown(_pull);
    // Going back needs a little more, so a finger resting on the edge doesn't
    // buzz again and again.
    final ready = _pull >= (_ready ? SwipeToQueue.enough - 5 : SwipeToQueue.enough);
    if (ready == _ready) return;
    setState(() => _ready = ready);
    if (ready) unawaited(HapticFeedback.mediumImpact());
  }

  void _end({required bool add}) {
    if (add && _ready) widget.onQueue();
    unawaited(_at.animateTo(0, duration: const Duration(milliseconds: 130), curve: Curves.easeInOut));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return RawGestureDetector(
      gestures: {
        _RightSwipe: GestureRecognizerFactoryWithHandlers<_RightSwipe>(_RightSwipe.new, (swipe) {
          swipe
            ..onStart = _start
            ..onUpdate = ((d) => _move(d.delta.dx))
            ..onEnd = ((_) => _end(add: true))
            ..onCancel = (() => _end(add: false))
            ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context);
        }),
      },
      child: AnimatedBuilder(
        animation: _at,
        builder: (context, row) {
          final gap = _at.value;
          return Stack(
            children: [
              Transform.translate(offset: Offset(gap, 0), child: row),
              if (gap > 0)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: gap,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 60),
                    color: _ready ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                    // In the middle of the gap, cut off while that is narrow.
                    child: ClipRect(
                      child: OverflowBox(
                        maxWidth: double.infinity,
                        child: Icon(Icons.queue_music_rounded, color: _ready ? scheme.onPrimaryContainer : scheme.onSurface),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// Only to the right: a swipe to the left is left to the page (see SwipeChips).
class _RightSwipe extends HorizontalDragGestureRecognizer {
  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind pointerDeviceKind, double? deviceTouchSlop) =>
      globalDistanceMoved > 0 && super.hasSufficientGlobalDistanceToAccept(pointerDeviceKind, deviceTouchSlop);
}
