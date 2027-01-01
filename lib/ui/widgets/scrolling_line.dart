import 'dart:async';

import 'package:flutter/material.dart';

/// One line that uses all the width there is. When it is still too long it
/// loops round like Spotify's: the start follows the end after a gap, and it
/// rests each time it is back at the beginning.
class ScrollingLine extends StatefulWidget {
  const ScrollingLine({super.key, required this.child});
  final Widget child;

  static const pause = Duration(seconds: 2);
  static const pixelsPerSecond = 30;
  static const gap = 48.0;

  @override
  State<ScrollingLine> createState() => _ScrollingLineState();
}

class _ScrollingLineState extends State<ScrollingLine> with SingleTickerProviderStateMixin {
  final _controller = ScrollController();
  /// Moves the line with jumps. (While a scroll view animates itself, taps
  /// don't reach what's in it, and the text here is made of links.)
  late final AnimationController _roller = AnimationController(vsync: this)
    ..addListener(() {
      if (_controller.hasClients) _controller.jumpTo(_roller.value * _distance);
    });
  double _distance = 0;
  bool _hovered = false;
  final _first = GlobalKey();
  Timer? _timer;
  bool _overflows = false;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _roller.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(ScrollingLine.pause, _roll);
  }

  Future<void> _roll() async {
    if (!mounted) return;
    final width = _first.currentContext?.size?.width;
    // Not for people who turned animations off.
    if (_hovered) return; // goes on when the pointer leaves
    if (_overflows && width != null && _controller.hasClients && !MediaQuery.disableAnimationsOf(context)) {
      // To where the second copy sits exactly where the first one started.
      _distance = width + ScrollingLine.gap;
      _roller.duration = Duration(milliseconds: (_distance * 1000 / ScrollingLine.pixelsPerSecond).round());
      await _roller.forward(from: _roller.value).orCancel.catchError((Object _) {});
      if (!mounted || !_roller.isCompleted) return;
      _roller.value = 0;
    }
    if (mounted) _wait();
  }

  /// Holds still under the mouse, so a link can be aimed at.
  void _hover(bool over) {
    _hovered = over;
    if (over) {
      _timer?.cancel();
      _roller.stop();
    } else {
      _wait();
    }
  }

  bool _measure(ScrollMetricsNotification n) {
    final width = _first.currentContext?.size?.width;
    if (width == null) return false;
    final overflows = width > n.metrics.viewportDimension + 0.5;
    if (overflows != _overflows) {
      setState(() => _overflows = overflows);
      if (!overflows) {
        _roller.value = 0;
        _controller.jumpTo(0);
        // That ended a roll under way.
        if (!_hovered) _wait();
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final loops = _overflows && !MediaQuery.disableAnimationsOf(context);
    final line = NotificationListener<ScrollMetricsNotification>(
      onNotification: _measure,
      child: SingleChildScrollView(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            KeyedSubtree(key: _first, child: widget.child),
            if (loops) ...[
              const SizedBox(width: ScrollingLine.gap),
              ExcludeSemantics(child: widget.child),
            ],
          ],
        ),
      ),
    );
    // Soft edges where text runs out of sight.
    return MouseRegion(onEnter: (_) => _hover(true), onExit: (_) => _hover(false), child: AnimatedBuilder(
      animation: _controller,
      child: line,
      builder: (context, child) {
        final moving = _controller.hasClients && _controller.offset > 0;
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: [
              moving ? Colors.transparent : Colors.white,
              Colors.white,
              Colors.white,
              _overflows ? Colors.transparent : Colors.white,
            ],
            stops: const [0, 0.06, 0.92, 1],
          ).createShader(bounds),
          child: child,
        );
      },
    ));
  }
}
