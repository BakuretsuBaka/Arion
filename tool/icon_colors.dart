// Makes the colour variants of the Android and iPhone icons from the red ones
// (after tool/ios_icon.dart, if that ran):
// dart run tool/icon_colors.dart
import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;

const red = (255, 30, 40);
const colors = {
  'orange': (255, 138, 30),
  'yellow': (255, 210, 30),
  'green': (46, 204, 85),
  'blue': (30, 140, 255),
  'indigo': (99, 82, 240),
  'violet': (186, 75, 232),
  'white': (244, 244, 244),
  'pink': (255, 46, 166),
  'cyan': (34, 215, 240),
  'lime': (166, 226, 46),
  'gold': (212, 170, 80),
};

/// Swaps the red of [source] for [to], keeping shading and soft edges. The
/// tile behind it is bluish, so it has no red to swap.
img.Image recolor(img.Image source, (int, int, int) to) {
  final out = source.clone();
  for (final p in out) {
    final amount = ((p.r - (p.g > p.b ? p.g : p.b)) / (red.$1 - red.$3)).clamp(0.0, 1.0);
    if (amount == 0) continue;
    int mix(num v, int from, int into) => (v + amount * (into - from)).round().clamp(0, 255);
    p
      ..r = mix(p.r, red.$1, to.$1)
      ..g = mix(p.g, red.$2, to.$2)
      ..b = mix(p.b, red.$3, to.$3);
  }
  return out;
}

void main() {
  const res = 'android/app/src/main/res';
  const catalogue = 'ios/Runner/Assets.xcassets';
  // The sizes iPhones and iPads use now; the App Store's isn't needed.
  final contents = jsonDecode(File('$catalogue/AppIcon.appiconset/Contents.json').readAsStringSync()) as Map;
  final iosImages = [
    for (final image in contents['images'] as List)
      if (!const {'50x50', '57x57', '72x72', '1024x1024'}.contains(image['size'])) image,
  ];
  img.Image read(String path) => img.decodePng(File(path).readAsBytesSync())!.convert(numChannels: 4);
  void write(String path, img.Image image) => File(path).writeAsBytesSync(img.encodePng(image, level: 9));

  File('$res/mipmap-xxxhdpi/ic_launcher.png').copySync('assets/icons/red.png');
  for (final MapEntry(key: name, value: color) in colors.entries) {
    for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
      write('$res/mipmap-$density/ic_launcher_$name.png', recolor(read('$res/mipmap-$density/ic_launcher.png'), color));
      write('$res/drawable-$density/ic_launcher_foreground_$name.png', recolor(read('$res/drawable-$density/ic_launcher_foreground.png'), color));
    }
    File('$res/mipmap-anydpi-v26/ic_launcher_$name.xml').writeAsStringSync(
        File('$res/mipmap-anydpi-v26/ic_launcher.xml').readAsStringSync().replaceFirst('@drawable/ic_launcher_foreground', '@drawable/ic_launcher_foreground_$name'));
    File('$res/mipmap-xxxhdpi/ic_launcher_$name.png').copySync('assets/icons/$name.png');

    final folder = '$catalogue/AppIcon-$name.appiconset';
    Directory(folder).createSync();
    File('$folder/Contents.json').writeAsStringSync(jsonEncode({...contents, 'images': iosImages}));
    for (final file in {for (final image in iosImages) image['filename'] as String}) {
      // Without an alpha channel, as Apple asks.
      write('$folder/$file', recolor(read('$catalogue/AppIcon.appiconset/$file'), color).convert(numChannels: 3));
    }
  }
}
