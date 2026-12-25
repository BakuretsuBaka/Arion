import 'dart:math';

import 'package:flutter/material.dart';

/// Arion's dolphin, leaping from one pool into another while something is
/// being brought in. It keeps still for those who turned animations off.
class SwimmingDolphin extends StatefulWidget {
  const SwimmingDolphin({super.key, this.size = 72, this.height = 140});
  final double size, height;

  @override
  State<SwimmingDolphin> createState() => _SwimmingDolphinState();
}

class _SwimmingDolphinState extends State<SwimmingDolphin> with SingleTickerProviderStateMixin {
  late final _swim = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  /// The part of a round spent in the air; the rest lets the splash settle.
  static const _leap = 0.82;

  /// How far above level the drawing already points.
  static const _drawn = -0.45;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _swim
        ..stop()
        ..value = _leap / 2;
    } else if (!_swim.isAnimating) {
      _swim.repeat();
    }
  }

  @override
  void dispose() {
    _swim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final size = widget.size;
    final dolphin = Image.asset('assets/dolphin.png', width: size, height: size, color: color);
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, box) {
          final width = min(box.maxWidth, size * 4.6);
          final water = widget.height - 20;
          final from = size * 0.75, to = width - size * 0.75;
          // Deep enough at both ends to be wholly under.
          final low = water + size * 0.55, rise = low - size * 0.45;
          return Center(
            child: SizedBox(
              width: width,
              height: widget.height,
              child: AnimatedBuilder(
                animation: _swim,
                child: dolphin,
                builder: (context, child) {
                  final t = _swim.value / _leap;
                  // Nose along the path: up, over and down.
                  final slope = -cos(pi * t.clamp(0, 1)) * pi * rise / (to - from);
                  return CustomPaint(
                    painter: _Pools(color: color, from: from, to: to, water: water, size: size, round: _swim.value),
                    child: ClipRect(
                      clipper: _AboveWater(water),
                      child: Stack(clipBehavior: Clip.none, children: [
                        if (t <= 1)
                          Positioned(
                            left: from + (to - from) * t - size / 2,
                            top: low - rise * sin(pi * t) - size / 2,
                            child: Transform.rotate(angle: atan(slope) - _drawn, child: child),
                          ),
                      ]),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}

class _AboveWater extends CustomClipper<Rect> {
  const _AboveWater(this.water);
  final double water;

  @override
  Rect getClip(Size s) => Rect.fromLTRB(0, -s.height, s.width, water);

  @override
  bool shouldReclip(_AboveWater old) => old.water != water;
}

/// The two pools, and the splash where the dolphin leaves and enters them.
class _Pools extends CustomPainter {
  const _Pools({required this.color, required this.from, required this.to, required this.water, required this.size, required this.round});
  final Color color;
  final double from, to, water, size, round;

  @override
  void paint(Canvas canvas, Size s) {
    for (final (x, splashed) in [(from, 0.06), (to, 0.70)]) {
      final pool = Rect.fromCenter(center: Offset(x + (x == from ? 6 : -6), water + 3), width: size * 1.35, height: 14);
      canvas.drawOval(pool, Paint()..color = color.withValues(alpha: 0.22));
      final since = (round - splashed) % 1;
      if (since > 0.3) continue;
      final age = since / 0.3;
      final fade = Paint()..color = color.withValues(alpha: 0.8 * (1 - age));
      canvas.drawOval(
        Rect.fromCenter(center: pool.center, width: pool.width * (0.5 + 0.7 * age), height: pool.height * (0.5 + 0.7 * age)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = fade.color,
      );
      // Drops thrown up and falling back.
      for (final (side, high) in const [(-1.0, 1.0), (-0.4, 1.5), (0.5, 1.3), (1.0, 0.8)]) {
        canvas.drawCircle(Offset(pool.center.dx + side * (10 + 18 * age), water - high * 26 * 4 * age * (1 - age)), 2.2 * (1 - age) + 0.6, fade);
      }
    }
  }

  @override
  bool shouldRepaint(_Pools old) => old.round != round || old.color != color || old.to != to;
}
