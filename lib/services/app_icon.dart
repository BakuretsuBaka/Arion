import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// The colour of the seahorse on Android's home screen.
class AppIcon {
  static const colors = [
    'red', 'orange', 'gold', 'yellow', 'lime', 'green', 'cyan', 'blue', 'indigo', 'violet', 'pink', 'white', //
  ];

  static bool get supported => Platform.isAndroid;

  /// Android switches to it when Arion is next left.
  static void set(String color) {
    if (!supported) return;
    unawaited(const MethodChannel('arion/icon').invokeMethod<void>('set', {'color': color}).catchError((Object _) {}));
  }
}
