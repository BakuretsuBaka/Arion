import 'dart:math';

import 'package:flutter/material.dart';

/// A slider track drawn as the song's loudness, like SoundCloud's: thin bars
/// standing on a line with a faint mirror below, bright up to the playhead.
class WaveformTrackShape extends SliderTrackShape with BaseSliderTrackShape {
  const WaveformTrackShape(this.levels);

  /// How far down the track the line the bars stand on is.
  static const line = 0.7;

  /// Loudness from 0 to 255, start to end.
  final List<int> levels;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    final rect = getPreferredRect(parentBox: parentBox, offset: offset, sliderTheme: sliderTheme, isEnabled: isEnabled, isDiscrete: isDiscrete);
    const pitch = 3.0, width = 2.0, least = 1.5, gap = 1.0;
    final bars = max(1, rect.width ~/ pitch);
    final step = rect.width / bars;
    // Most songs sit near their loudest throughout, a solid block if drawn as
    // read, so the heights are spread over the song's own range.
    final sorted = List.of(levels)..sort();
    final quiet = sorted[sorted.length ~/ 20], loud = max(sorted.last, quiet + 1);
    final floor = rect.top + rect.height * line;
    final shapes = Path(), mirror = Path();
    for (var i = 0; i < bars; i++) {
      final from = i * levels.length ~/ bars;
      final to = max(from + 1, (i + 1) * levels.length ~/ bars);
      var sum = 0;
      for (var j = from; j < to; j++) {
        sum += levels[j];
      }
      final share = ((sum / (to - from) - quiet) / (loud - quiet)).clamp(0.0, 1.0);
      final height = max(least, pow(share, 1.5) * (floor - rect.top));
      final x = rect.left + (textDirection == TextDirection.ltr ? i : bars - 1 - i) * step;
      final w = min(width, step);
      shapes.addRect(Rect.fromLTWH(x, floor - height, w, height));
      mirror.addRect(Rect.fromLTWH(x, floor + gap, w, max(least, height * (rect.bottom - floor - gap) / (floor - rect.top))));
    }
    final color = sliderTheme.activeTrackColor!;
    void draw(double strength) {
      context.canvas.drawPath(shapes, Paint()..color = color.withValues(alpha: strength));
      context.canvas.drawPath(mirror, Paint()..color = color.withValues(alpha: strength * 0.45));
    }

    draw(0.3);
    // Cut at the playhead itself, not bar by bar, so it moves evenly.
    context.canvas.save();
    context.canvas.clipRect(textDirection == TextDirection.ltr
        ? Rect.fromLTRB(rect.left, rect.top, thumbCenter.dx, rect.bottom)
        : Rect.fromLTRB(thumbCenter.dx, rect.top, rect.right, rect.bottom));
    draw(1);
    context.canvas.restore();
  }
}
