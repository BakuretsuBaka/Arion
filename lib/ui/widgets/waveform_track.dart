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

  static const _pitch = 3.0, _width = 2.0;

  /// How far into a track [track] wide the bright part reaches, for a playhead
  /// [at] that far from where the song starts. It only travels over the bars:
  /// crossing the gaps at an even pace, the fill would stop at each one.
  /// Right to left, a bar's gap comes before it.
  @visibleForTesting
  static double filled(double at, double track, {bool rightToLeft = false}) {
    final step = track / max(1, track ~/ _pitch);
    final width = min(_width, step);
    final bar = at ~/ step;
    final within = (at - bar * step) / step * width;
    return min(track, bar * step + (rightToLeft ? step - width : 0) + within);
  }

  static (List<int>, Rect, TextDirection, Path, Path)? _drawn;

  (Path, Path) _bars(Rect rect, TextDirection textDirection, double gap) {
    const least = 1.5;
    final bars = max(1, rect.width ~/ _pitch);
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
      final w = min(_width, step);
      shapes.addRect(Rect.fromLTWH(x, floor - height, w, height));
      mirror.addRect(Rect.fromLTWH(x, floor + gap, w, max(least, height * (rect.bottom - floor - gap) / (floor - rect.top))));
    }
    return (shapes, mirror);
  }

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
    const gap = 1.0;
    // Dragging repaints every frame and only the playhead moves, so the bars
    // are worked out once per song and size.
    var drawn = _drawn;
    if (drawn == null || !identical(drawn.$1, levels) || drawn.$2 != rect || drawn.$3 != textDirection) {
      final (shapes, mirror) = _bars(rect, textDirection, gap);
      drawn = _drawn = (levels, rect, textDirection, shapes, mirror);
    }
    final (_, _, _, shapes, mirror) = drawn;
    final color = sliderTheme.activeTrackColor!;
    void draw(double strength) {
      context.canvas.drawPath(shapes, Paint()..color = color.withValues(alpha: strength));
      context.canvas.drawPath(mirror, Paint()..color = color.withValues(alpha: strength * 0.45));
    }

    draw(0.3);
    // Cut within a bar, not bar by bar, so it moves evenly.
    final ltr = textDirection == TextDirection.ltr;
    final cut = filled(ltr ? thumbCenter.dx - rect.left : rect.right - thumbCenter.dx, rect.width, rightToLeft: !ltr);
    context.canvas.save();
    context.canvas.clipRect(ltr
        ? Rect.fromLTRB(rect.left, rect.top, rect.left + cut, rect.bottom)
        : Rect.fromLTRB(rect.right - cut, rect.top, rect.right, rect.bottom));
    draw(1);
    context.canvas.restore();
  }
}
