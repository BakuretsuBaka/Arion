import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// iOS can move an app's folder when it is updated or installed again, and
/// what Arion saved names its files by their full paths. When [home] is not
/// where it was, those paths are written anew, before anything reads them.
Future<void> followIosContainer({required String home, required Directory support, required SharedPreferences prefs}) async {
  final before = prefs.getString('ios.home');
  if (before == home) return;
  if (before != null) {
    if (support.existsSync()) {
      await for (final file in support.list(recursive: true, followLinks: false)) {
        // yt-dlp's own folder holds nothing of yours.
        if (file is! File || !file.path.endsWith('.json') || file.path.contains('/yt-dlp-py/')) continue;
        try {
          final text = await file.readAsString();
          if (!text.contains(before)) continue;
          // Whole or not at all: the library is among these.
          final next = File('${file.path}.moving');
          await next.writeAsString(text.replaceAll(before, home), flush: true);
          await next.rename(file.path);
        } on Exception {
          // Not text after all; left as it is.
        }
      }
    }
    for (final key in prefs.getKeys()) {
      final value = prefs.get(key);
      if (value is String && value.contains(before)) {
        await prefs.setString(key, value.replaceAll(before, home));
      } else if (value is List && value.any((v) => '$v'.contains(before))) {
        await prefs.setStringList(key, [for (final v in value) '$v'.replaceAll(before, home)]);
      }
    }
  }
  // Last, so that a start cut short does the rest next time.
  await prefs.setString('ios.home', home);
}
