import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:arion/services/app_icon.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the iPhone icons fill their square: iOS rounds the corners itself', (tester) async {
    await tester.runAsync(() async {
      for (final file in Directory('ios/Runner/Assets.xcassets').listSync(recursive: true).whereType<File>()) {
        if (!file.path.contains('.appiconset') || !file.path.endsWith('.png')) continue;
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

  test('every colour in Settings has its iPhone icon', () {
    for (final color in AppIcon.colors.where((c) => c != 'red')) {
      final folder = 'ios/Runner/Assets.xcassets/AppIcon-$color.appiconset';
      final images = (jsonDecode(File('$folder/Contents.json').readAsStringSync()) as Map)['images'] as List;
      expect(images, isNotEmpty);
      for (final image in images) {
        expect(File('$folder/${image['filename']}').existsSync(), isTrue, reason: '$color ${image['filename']}');
      }
    }
    // Without it Xcode leaves all but the red one out of the app.
    final project = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect('ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES'.allMatches(project), hasLength(3));
  });

  testWidgets('a colour the phone refuses is reported', (tester) async {
    const channel = MethodChannel('arion/icon');
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.arguments);
      return asked.length == 1 ? null : throw PlatformException(code: 'icon');
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    expect(await AppIcon.set('blue'), isTrue);
    expect(await AppIcon.set('green'), isFalse);
    expect(asked, [{'color': 'blue'}, {'color': 'green'}]);
  });
}
