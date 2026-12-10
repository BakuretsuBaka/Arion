import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// [source] decoded for a square tile it fills: the shorter side gets [side]
/// pixels. (ResizeImage fits the whole picture inside the box, so a wide one
/// came out too small and was stretched back up, which blurs.)
@immutable
class CoverImage<T extends Object> extends ImageProvider<(T, int)> {
  const CoverImage(this.source, this.side);

  final ImageProvider<T> source;
  final int side;

  /// Small tiles are decoded a bit larger and scaled down when drawn, which
  /// looks cleaner than shrinking a big picture straight to a few pixels.
  static int sideFor(double pixels) => math.max(128, ((pixels.ceil() + 31) ~/ 32) * 32);

  @override
  Future<(T, int)> obtainKey(ImageConfiguration configuration) => source.obtainKey(configuration).then((key) => (key, side));

  @override
  ImageStreamCompleter loadImage((T, int) key, ImageDecoderCallback decode) {
    Future<ui.Codec> sized(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) => decode(
      buffer,
      getTargetSize: (width, height) {
        // Never enlarged.
        if (math.min(width, height) <= side) return ui.TargetImageSize(width: width, height: height);
        return width < height ? ui.TargetImageSize(width: side) : ui.TargetImageSize(height: side);
      },
    );
    return source.loadImage(key.$1, sized);
  }
}
