import 'dart:math';

import 'package:flutter/material.dart';

/// Arion's dolphin, leaping from one pool into another while something is
/// being brought in. It keeps still for those who turned animations off.
class SwimmingDolphin extends StatefulWidget {
  const SwimmingDolphin({super.key, this.size = 72, this.height = 140, this.from, this.to});
  final double size, height;

  /// Shown under the pool it leaps from, and under the one it lands in.
  final String? from, to;

  @override
  State<SwimmingDolphin> createState() => _SwimmingDolphinState();
}

class _SwimmingDolphinState extends State<SwimmingDolphin> with SingleTickerProviderStateMixin {
  late final _swim = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  /// The part of a round spent in the air; the rest lets the splash settle.
  static const _leap = 0.82;

  /// How far above level each drawing points, in degrees: the body bends
  /// from climbing to diving.
  static const _poses = [51, 31, 17, 5, -6, -24, -40, -62];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // All read before the first leap, or a pose would blink in.
    for (var i = 0; i < _poses.length; i++) {
      precacheImage(AssetImage('assets/dolphin/$i.png'), context);
    }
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
    // The drawings leave a margin for their longest reach.
    final frame = size * 1.1;
    return LayoutBuilder(
        builder: (context, box) {
          final width = min(box.maxWidth, size * 4.6);
          final water = widget.height - 20;
          final left = size * 0.75, right = width - size * 0.75;
          // Deep enough at both ends to be wholly under.
          final low = water + size * 0.55, rise = low - size * 0.45;
          // The share of the leap spent under water at each end. The path
          // runs that much past the pools, so it surfaces and dives in their
          // middles.
          final under = asin(size * 0.55 / rise) / pi;
          final span = (right - left) / (1 - 2 * under);
          Widget count(double x, String text) => Positioned(
            left: x - size * 0.75,
            width: size * 1.5,
            top: 0,
            child: Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
          );
          final pools = SizedBox(
              width: width,
              height: widget.height,
              child: AnimatedBuilder(
                animation: _swim,
                builder: (context, _) {
                  final t = _swim.value / _leap;
                  // Nose along the path: up, over and down.
                  final slope = -cos(pi * t.clamp(0, 1)) * pi * rise / span;
                  // The drawing nearest that heading, turned the rest of the way.
                  final heading = -atan(slope) * 180 / pi;
                  var pose = 0;
                  for (var i = 1; i < _poses.length; i++) {
                    if ((_poses[i] - heading).abs() < (_poses[pose] - heading).abs()) pose = i;
                  }
                  return CustomPaint(
                    painter: _Pools(color: color, from: left, to: right, water: water, size: size, round: _swim.value, out: under * _leap, back: (1 - under) * _leap),
                    child: ClipRect(
                      clipper: _AboveWater(water),
                      child: Stack(clipBehavior: Clip.none, children: [
                        if (t <= 1)
                          Positioned(
                            left: left + span * (t - under) - frame / 2,
                            top: low - rise * sin(pi * t) - frame / 2,
                            child: Transform.rotate(
                              angle: (_poses[pose] - heading) * pi / 180,
                              child: Image.asset('assets/dolphin/$pose.png', width: frame, height: frame, color: color, gaplessPlayback: true),
                            ),
                          ),
                      ]),
                    ),
                  );
                },
              ),
          );
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ExcludeSemantics(child: pools),
              if (widget.from != null || widget.to != null)
                SizedBox(
                  width: width,
                  height: MediaQuery.textScalerOf(context).scale(16) * 1.5,
                  child: Stack(clipBehavior: Clip.none, children: [
                    if (widget.from case final text?) count(left, text),
                    if (widget.to case final text?) count(right, text),
                  ]),
                ),
            ]),
          );
        },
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
  const _Pools({required this.color, required this.from, required this.to, required this.water, required this.size, required this.round, required this.out, required this.back});
  final Color color;
  final double from, to, water, size, round;

  /// When in the round it leaves the one pool and reaches the other.
  final double out, back;

  @override
  void paint(Canvas canvas, Size s) {
    for (final (x, splashed) in [(from, out - 0.02), (to, back - 0.04)]) {
      final pool = Rect.fromCenter(center: Offset(x, water + 3), width: size * 1.35, height: 14);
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
