import 'dart:math';

import 'package:flutter/material.dart';

/// A slider track drawn as the song's loudness in thin bars: bright up to the
/// playhead, dim after it. The slider stays the same otherwise.
class WaveformTrackShape extends SliderTrackShape with BaseSliderTrackShape {
  const WaveformTrackShape(this.levels);

  /// Bar heights from 0 to 255, start to end.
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
    const pitch = 6.0, width = 4.0, dash = 2.0;
    final bars = max(1, rect.width ~/ pitch);
    final step = rect.width / bars;
    final played = Paint()..color = sliderTheme.activeTrackColor!;
    final left = Paint()..color = sliderTheme.activeTrackColor!.withValues(alpha: 0.35);
    for (var i = 0; i < bars; i++) {
      final from = i * levels.length ~/ bars;
      final to = max(from + 1, (i + 1) * levels.length ~/ bars);
      var sum = 0;
      for (var j = from; j < to; j++) {
        sum += levels[j];
      }
      final height = max(dash, sum / (to - from) / 255 * rect.height);
      final x = rect.left + (textDirection == TextDirection.ltr ? i : bars - 1 - i) * step;
      final bar = RRect.fromRectAndRadius(Rect.fromLTWH(x, rect.center.dy - height / 2, min(width, step), height), const Radius.circular(2));
      final passed = textDirection == TextDirection.ltr ? x < thumbCenter.dx : x > thumbCenter.dx;
      context.canvas.drawRRect(bar, passed ? played : left);
    }
  }
}
