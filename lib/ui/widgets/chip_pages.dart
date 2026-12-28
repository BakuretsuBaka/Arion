import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// One row of chips to choose from, scrolling sideways. A chip chosen by
/// swiping the page below comes into view by itself.
class ChipRow<T> extends StatefulWidget {
  const ChipRow({super.key, required this.chips, required this.selected, required this.onSelected, this.padding = EdgeInsets.zero});
  final List<(T, String)> chips;
  final T selected;
  final ValueChanged<T> onSelected;
  final EdgeInsets padding;

  @override
  State<ChipRow<T>> createState() => _ChipRowState<T>();
}

class _ChipRowState<T> extends State<ChipRow<T>> {
  final _keys = <T, GlobalKey>{};

  @override
  void didUpdateWidget(ChipRow<T> old) {
    super.didUpdateWidget(old);
    if (old.selected == widget.selected) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _keys[widget.selected]?.currentContext;
      if (!mounted || chip == null) return;
      // Only as far as needed: a tap on a chip in view leaves the row alone.
      for (final edge in [ScrollPositionAlignmentPolicy.keepVisibleAtEnd, ScrollPositionAlignmentPolicy.keepVisibleAtStart]) {
        final position = Scrollable.of(chip).position;
        final before = position.pixels;
        unawaited(Scrollable.ensureVisible(chip, alignmentPolicy: edge, duration: const Duration(milliseconds: 200), curve: Curves.easeOut));
        if (position.isScrollingNotifier.value || position.pixels != before) break;
      }
    });
  }

  // Not a ListView: that one doesn't build a chip that is far out of view, so
  // there would be nothing to scroll to.
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: widget.padding,
    child: Row(children: [
      for (final (value, label) in widget.chips)
        Padding(
          key: _keys[value] ??= GlobalKey(),
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(label: Text(label), selected: widget.selected == value, onSelected: (_) => widget.onSelected(value)),
        ),
    ]),
  );
}

/// Swipe the page under a [ChipRow] left for the next chip, right for the one
/// before.
///
/// Not a PageView: it turns the page at a short flick, and this must not
/// happen by accident. It takes a long and straight swipe, and what scrolls
/// sideways by itself, or a song swiped into the queue, goes first.
class SwipeChips<T> extends StatefulWidget {
  const SwipeChips({super.key, required this.chips, required this.selected, required this.onSelected, required this.child, this.enabled = true});
  final List<(T, String)> chips;
  final T selected;
  final ValueChanged<T> onSelected;
  final Widget child;
  final bool enabled;

  /// The part of the page's width a finger has to cross, and at least how much.
  static const part = 0.4, least = 140.0;

  @override
  State<SwipeChips<T>> createState() => _SwipeChipsState<T>();
}

class _SwipeChipsState<T> extends State<SwipeChips<T>> with SingleTickerProviderStateMixin {
  /// Where the page is.
  late final _at = AnimationController.unbounded(vsync: this);
  double _width = 0;

  /// A swipe is finishing: another one has to wait for it.
  bool _leaving = false;

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  /// The chip [by] places on, if there is one.
  T? _beside(int by) {
    final at = widget.chips.indexWhere((c) => c.$1 == widget.selected);
    final to = at + by;
    return at < 0 || to < 0 || to >= widget.chips.length ? null : widget.chips[to].$1;
  }

  void _move(double by) {
    if (_leaving) return;
    final to = _at.value + by;
    // With nothing on that side the page hardly gives way.
    _at.value += _beside(to < 0 ? 1 : -1) == null ? by / 5 : by;
  }

  void _settle() {
    // Also comes after every tap and scroll that was no swipe.
    if (!_leaving && _at.value != 0) unawaited(_at.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut));
  }

  void _end(Offset moved, double speed) {
    if (_leaving) return;
    final side = moved.dx.sign;
    final next = _beside(side < 0 ? 1 : -1);
    final enough = moved.dx.abs() >= max(SwipeChips.least, _width * SwipeChips.part);
    final straight = moved.dy.abs() <= moved.dx.abs() / 2;
    // On its way back when it was let go: a change of mind.
    final back = speed * side < -100;
    if (next == null || !enough || !straight || back) return _settle();
    unawaited(_go(next, side));
  }

  Future<void> _go(T next, double side) async {
    _leaving = true;
    unawaited(HapticFeedback.selectionClick());
    await _at.animateTo(side * _width, duration: const Duration(milliseconds: 120), curve: Curves.easeIn);
    if (!mounted) return;
    widget.onSelected(next);
    _at.value = -side * _width / 2;
    await _at.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic);
    _leaving = false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    _width = box.maxWidth;
    return RawGestureDetector(
      gestures: {
        if (widget.enabled)
          _LongSwipe: GestureRecognizerFactoryWithHandlers<_LongSwipe>(_LongSwipe.new, (swipe) {
            swipe
              ..onStart = ((_) {
                if (!_leaving) _at.stop();
              })
              ..onUpdate = ((d) => _move(d.delta.dx))
              ..onEnd = ((d) => _end(swipe.moved, d.primaryVelocity ?? 0))
              ..onCancel = _settle;
          }),
      },
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _at,
          builder: (context, page) => Transform.translate(
            offset: Offset(_at.value, 0),
            child: Opacity(opacity: _width <= 0 ? 1 : (1 - _at.value.abs() / _width).clamp(0.0, 1.0), child: page),
          ),
          child: widget.child,
        ),
      ),
    );
  });
}

/// A sideways drag that only begins after a good and straight bit of way, so
/// anything else the finger may mean wins first. Fingers only: a trackpad's
/// sideways scroll is no swipe.
class _LongSwipe extends HorizontalDragGestureRecognizer {
  _LongSwipe() : super(supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus});

  static const _begin = 48.0;

  /// From where the finger came down.
  Offset moved = Offset.zero;
  Offset _from = Offset.zero;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _from = event.position;
    moved = Offset.zero;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) moved = event.position - _from;
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind pointerDeviceKind, double? deviceTouchSlop) =>
      moved.dx.abs() >= _begin && moved.dy.abs() <= moved.dx.abs() / 3;
}
