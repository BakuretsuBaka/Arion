mobile_scanner 7.5.1 (https://pub.dev/packages/mobile_scanner, see LICENSE),
without its Android half: that one reads codes with Google's ML Kit, which is
closed source. Arion uses it on macOS only, where it reads with Apple's Vision;
on Android see lib/ui/qr_camera.dart.

To update: copy `lib`, `darwin`, `LICENSE` and `pubspec.yaml` from the new
version and delete the `android` entry under `flutter: plugin: platforms`.
