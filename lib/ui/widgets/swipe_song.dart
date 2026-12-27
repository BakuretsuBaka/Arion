import 'dart:async';

import 'package:flutter/material.dart';

/// Swipe for the next or the previous song, like Spotify: what is swiped
/// follows the finger and leaves, and the new song comes in from the other side.
class SwipeSong extends StatefulWidget {
  const SwipeSong({super.key, required this.onNext, required this.onPrevious, required this.child, this.clip = false});
  final Future<void> Function() onNext, onPrevious;
  final Widget child;

  /// Keeps the slide inside its own box, beside buttons that stay put.
  final bool clip;

  @override
  State<SwipeSong> createState() => _SwipeSongState();
}

class _SwipeSongState extends State<SwipeSong> with SingleTickerProviderStateMixin {
  /// How far it is moved, in widths: below 0 is to the left.
  late final _at = AnimationController.unbounded(vsync: this);

  /// A swipe is finishing: another one has to wait for it.
  bool _leaving = false;

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  Future<void> _go(int side) async {
    _leaving = true;
    await _at.animateTo(side.toDouble(), duration: const Duration(milliseconds: 140), curve: Curves.easeIn);
    if (!mounted) return;
    unawaited(side < 0 ? widget.onNext() : widget.onPrevious());
    _at.value = -side * 0.5;
    await _at.animateTo(0, duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic);
    _leaving = false;
  }

  void _settle() => unawaited(_at.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut));

  @override
  Widget build(BuildContext context) {
    final moving = LayoutBuilder(builder: (context, box) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) {
          if (!_leaving) _at.value += d.delta.dx / box.maxWidth;
        },
        onHorizontalDragEnd: (d) {
          if (_leaving) return;
          final speed = d.primaryVelocity ?? 0;
          if (speed < -300 || (speed <= 0 && _at.value < -0.25)) {
            unawaited(_go(-1));
          } else if (speed > 300 || (speed >= 0 && _at.value > 0.25)) {
            unawaited(_go(1));
          } else {
            _settle();
          }
        },
        onHorizontalDragCancel: () {
          if (!_leaving) _settle();
        },
        child: AnimatedBuilder(
          animation: _at,
          builder: (context, child) => Transform.translate(
            offset: Offset(_at.value * box.maxWidth, 0),
            child: Opacity(opacity: (1 - _at.value.abs()).clamp(0.0, 1.0), child: child),
          ),
          child: widget.child,
        ),
      );
    });
    return widget.clip ? ClipRect(child: moving) : moving;
  }
}
