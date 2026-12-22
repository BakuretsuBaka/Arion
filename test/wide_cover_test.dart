import 'package:arion/services/square_cover.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('a wide video frame is cut square, a proper cover is left alone', () {
    final wide = img.encodeJpg(img.Image(width: 160, height: 90));
    final cut = img.decodeImage(cropWideCover(wide))!;
    expect((cut.width, cut.height), (90, 90));
    for (final size in [(100, 100), (110, 100), (100, 140)]) {
      final cover = img.encodeJpg(img.Image(width: size.$1, height: size.$2));
      expect(cropWideCover(cover), same(cover), reason: '$size');
    }
  });
}
