import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the iPhone icons fill their square: iOS rounds the corners itself', (tester) async {
    await tester.runAsync(() async {
      for (final file in Directory('ios/Runner/Assets.xcassets/AppIcon.appiconset').listSync().whereType<File>()) {
        if (!file.path.endsWith('.png')) continue;
        final image = (await (await ui.instantiateImageCodec(file.readAsBytesSync())).getNextFrame()).image;
        final data = (await image.toByteData())!;
        for (final (x, y) in [(0, 0), (image.width - 1, 0), (0, image.height - 1), (image.width - 1, image.height - 1)]) {
          final at = (y * image.width + x) * 4;
          // No white margin, and nothing see-through.
          expect(data.getUint8(at) < 100 && data.getUint8(at + 3) == 255, isTrue, reason: '${file.path} at $x,$y');
        }
      }
    });
  });
}
