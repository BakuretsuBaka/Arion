import 'dart:async';
import 'dart:ui' as ui;

import 'package:arion/ui/widgets/cover_image.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a wide cover keeps enough height for a square tile', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const ui.Color(0xFF336699), ui.BlendMode.src);
      final picture = await recorder.endRecording().toImage(640, 360);
      final png = (await picture.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();

      Future<(int, int)> decoded(ImageProvider provider) {
        final done = Completer<(int, int)>();
        provider.resolve(ImageConfiguration.empty).addListener(
          ImageStreamListener((info, _) => done.complete((info.image.width, info.image.height))),
        );
        return done.future;
      }

      expect(await decoded(CoverImage(MemoryImage(png), 128)), (228, 128));
      // Never enlarged.
      expect(await decoded(CoverImage(MemoryImage(png), 512)), (640, 360));
    });
    expect(CoverImage.sideFor(48), 128);
    expect(CoverImage.sideFor(300), 320);
  });
}
