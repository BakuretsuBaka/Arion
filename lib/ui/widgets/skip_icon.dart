import 'dart:math';

import 'package:flutter/material.dart';

/// An open circle with an arrowhead and the number of seconds inside, drawn
/// as one thin line like Spotify's (Material has no 15-second icons).
class SkipIcon extends StatelessWidget {
  const SkipIcon({super.key, required this.seconds, this.forward = true});
  final int seconds;
  final bool forward;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface;
    return SizedBox.square(
      dimension: 30,
      child: CustomPaint(
        painter: _SkipArrow(color, forward),
        child: Center(
          child: Text(
            '$seconds',
            textScaler: TextScaler.noScaling,
            style: TextStyle(color: color, fontSize: 10, height: 1, fontWeight: FontWeight.w700, letterSpacing: -0.3),
          ),
        ),
      ),
    );
  }
}

class _SkipArrow extends CustomPainter {
  const _SkipArrow(this.color, this.forward);
  final Color color;
  final bool forward;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    const radius = 11.5;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // Going back is the mirror image.
    if (!forward) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    // Clockwise from the upper right round to the top, where the arrow is.
    canvas.drawArc(Rect.fromCircle(center: center, radius: radius), -pi / 5, 2 * pi - 3 * pi / 10, false, line);
    final tip = center + const Offset(2.5, -radius);
    canvas.drawPath(
      Path()
        ..moveTo(tip.dx - 3.5, tip.dy - 3.5)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(tip.dx - 3.5, tip.dy + 3.5),
      line,
    );
  }

  @override
  bool shouldRepaint(_SkipArrow old) => old.color != color || old.forward != forward;
}
