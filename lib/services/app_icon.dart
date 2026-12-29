import 'dart:io';

import 'package:flutter/services.dart';

/// The colour of the seahorse on the home screen of Android and iPhone.
class AppIcon {
  static const colors = [
    'red', 'orange', 'gold', 'yellow', 'lime', 'green', 'cyan', 'blue', 'indigo', 'violet', 'pink', 'white', //
  ];

  static bool get supported => Platform.isAndroid || Platform.isIOS;

  /// Whether it worked. iOS switches at once and says so in a message of its
  /// own; Android when Arion is next left.
  static Future<bool> set(String color) async {
    try {
      await const MethodChannel('arion/icon').invokeMethod<void>('set', {'color': color});
      return true;
    } catch (_) {
      return false;
    }
  }
}
