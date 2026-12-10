import 'dart:async';

import 'package:flutter/material.dart';

/// One line that uses all the width there is. When it is still too long it
/// rolls to the end and back, like Spotify.
class ScrollingLine extends StatefulWidget {
  const ScrollingLine({super.key, required this.child});
  final Widget child;

  static const pause = Duration(seconds: 2);
  static const pixelsPerSecond = 30;

  @override
  State<ScrollingLine> createState() => _ScrollingLineState();
}

class _ScrollingLineState extends State<ScrollingLine> {
  final _controller = ScrollController();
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
    _controller.dispose();
    super.dispose();
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(ScrollingLine.pause, _roll);
  }

  Future<void> _roll() async {
    if (!mounted || !_controller.hasClients) return;
    final end = _controller.position.maxScrollExtent;
    // Not for people who turned animations off.
    if (end > 0 && !MediaQuery.disableAnimationsOf(context)) {
      final target = _controller.offset < end - 0.5 ? end : 0.0;
      final distance = (target - _controller.offset).abs();
      await _controller.animateTo(
        target,
        duration: Duration(milliseconds: (distance * 1000 / ScrollingLine.pixelsPerSecond).round() + 1),
        curve: Curves.linear,
      );
    }
    if (mounted) _wait();
  }

  @override
  Widget build(BuildContext context) {
    final line = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) {
        final overflows = n.metrics.maxScrollExtent > 0;
        if (overflows != _overflows) setState(() => _overflows = overflows);
        return false;
      },
      child: SingleChildScrollView(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: widget.child,
      ),
    );
    // A soft right edge says there is more.
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => LinearGradient(
        colors: [Colors.white, Colors.white, _overflows ? Colors.transparent : Colors.white],
        stops: const [0, 0.92, 1],
      ).createShader(bounds),
      child: line,
    );
  }
}
