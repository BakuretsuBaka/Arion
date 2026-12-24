import 'dart:typed_data';

import 'package:arion/ui/qr_camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zxing2/qrcode.dart';

void main() {
  test('reads a code from a camera frame, also turned and with padded rows', () {
    const text = 'arion-jam:made-up-invite-0123456789';
    final matrix = Encoder.encode(text, ErrorCorrectionLevel.l).matrix!;
    const scale = 6, width = 640, height = 480, stride = 704;
    for (final turned in [false, true]) {
      final frame = Uint8List(stride * height)..fillRange(0, stride * height, 230);
      final left = (width - matrix.width * scale) ~/ 2, top = (height - matrix.height * scale) ~/ 2;
      for (var y = 0; y < matrix.height * scale; y++) {
        for (var x = 0; x < matrix.width * scale; x++) {
          final dark = turned ? matrix.get(y ~/ scale, matrix.width - 1 - x ~/ scale) : matrix.get(x ~/ scale, y ~/ scale);
          if (dark == 1) frame[(top + y) * stride + left + x] = 20;
        }
      }
      expect(qrInFrame(frame, width, height, stride), text);
    }
    expect(qrInFrame(Uint8List(width * height), width, height, width), isNull);
  });
}
