// The iPhone icon: iOS rounds the corners itself and allows nothing
// see-through, so the background of assets/icon.png is drawn to the edges and
// the seahorse put where it sits there. Then `sips` makes the sizes.
//
//   flutter test tool/ios_icon.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _image(String path) async =>
    (await (await ui.instantiateImageCodec(await File(path).readAsBytes())).getNextFrame()).image;

/// The box around the pixels [test] takes.
Future<Rect> _bounds(ui.Image image, bool Function(int r, int g, int b, int a) test) async {
  final data = (await image.toByteData())!;
  var box = Rect.zero;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final at = (y * image.width + x) * 4;
      if (!test(data.getUint8(at), data.getUint8(at + 1), data.getUint8(at + 2), data.getUint8(at + 3))) continue;
      final pixel = Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1);
      box = box == Rect.zero ? pixel : box.expandToInclude(pixel);
    }
  }
  return box;
}

void main() {
  testWidgets('draws the iPhone icons', (tester) async {
    await tester.runAsync(() async {
      final icon = await _image('assets/icon.png'), seahorse = await _image('assets/icon_foreground.png');
      final square = await _bounds(icon, (r, g, b, a) => a > 200);
      final there = await _bounds(icon, (r, g, b, a) => a > 200 && r > 150 && g < 80);
      final here = await _bounds(seahorse, (r, g, b, a) => a > 128);
      final data = (await icon.toByteData())!;
      Color at(double x, double y) {
        final i = (y.round() * icon.width + x.round()) * 4;
        return Color.fromARGB(255, data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
      }

      const size = 1024.0;
      final scale = size / square.width;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const all = Rect.fromLTWH(0, 0, size, size);
      canvas.drawRect(
        all,
        Paint()
          ..shader = ui.Gradient.linear(Offset.zero, const Offset(size, size), [
            at(square.left + 130, square.top + 130),
            at(square.center.dx + 250, square.center.dy - 50),
            at(square.right - 130, square.bottom - 130),
          ], [0, 0.55, 1]),
      );
      final height = there.height * scale;
      final width = here.width * height / here.height;
      final centre = (there.center - square.topLeft) * scale;
      canvas.drawImageRect(seahorse, here, Rect.fromCenter(center: centre, width: width, height: height), Paint()..filterQuality = FilterQuality.high);
      final master = await recorder.endRecording().toImage(1024, 1024);
      const folder = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
      final big = '$folder/Icon-App-1024x1024@1x.png';
      File(big).writeAsBytesSync((await master.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      // Without an alpha channel, as Apple asks: by way of a JPEG.
      final flat = '${Directory.systemTemp.path}/arion_icon.jpg';
      Process.runSync('sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '100', big, '--out', flat]);
      Process.runSync('sips', ['-s', 'format', 'png', flat, '--out', big]);
      for (final file in Directory(folder).listSync().whereType<File>()) {
        final match = RegExp(r'Icon-App-([\d.]+)x[\d.]+@(\d)x\.png$').firstMatch(file.path);
        if (match == null || file.path.endsWith('1024x1024@1x.png')) continue;
        final side = (double.parse(match[1]!) * int.parse(match[2]!)).round();
        Process.runSync('sips', ['-z', '$side', '$side', big, '--out', file.path]);
      }
    });
  });
}
