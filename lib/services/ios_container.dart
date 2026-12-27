import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// iOS can move an app's folder when it is updated or installed again, and
/// what Arion saved names its files by their full paths. When [home] is not
/// where it was, those paths are written anew, before anything reads them.
Future<void> followIosContainer({required String home, required Directory support, required SharedPreferences prefs}) async {
  final before = prefs.getString('ios.home');
  if (before == home) return;
  if (before != null && before.isEmpty) {
    // Test builds looked for the folder in the wrong place and saved paths
    // like "./Documents/…", which lead nowhere.
    await _rewrite(support, prefs, {
      for (final wrong in const ['./Documents/', '/Documents/']) wrong: '$home/Documents/',
    }, atStartOnly: true);
  } else if (before != null) {
    await _rewrite(support, prefs, {before: home});
  }
  // Last, so that a start cut short does the rest next time.
  await prefs.setString('ios.home', home);
}

/// Replaces [paths] in the settings and saved files. With [atStartOnly], only
/// where a path begins: at the start of a setting or of a JSON string.
Future<void> _rewrite(Directory support, SharedPreferences prefs, Map<String, String> paths, {bool atStartOnly = false}) async {
  String moved(String text, {bool json = false}) {
    for (final MapEntry(key: from, value: to) in paths.entries) {
      if (!atStartOnly) {
        text = text.replaceAll(from, to);
      } else if (json) {
        text = text.replaceAll('"$from', '"$to');
      } else if (text.startsWith(from)) {
        text = '$to${text.substring(from.length)}';
      }
    }
    return text;
  }

  if (support.existsSync()) {
    await for (final file in support.list(recursive: true, followLinks: false)) {
      // yt-dlp's own folder holds nothing of yours.
      if (file is! File || !file.path.endsWith('.json') || file.path.contains('/yt-dlp-py/')) continue;
      try {
        final text = await file.readAsString();
        final changed = moved(text, json: true);
        if (changed == text) continue;
        // Whole or not at all: the library is among these.
        final next = File('${file.path}.moving');
        await next.writeAsString(changed, flush: true);
        await next.rename(file.path);
      } on Exception {
        // Not text after all; left as it is.
      }
    }
  }
  for (final key in prefs.getKeys()) {
    final value = prefs.get(key);
    if (value is String && moved(value) != value) {
      await prefs.setString(key, moved(value));
    } else if (value is List && value.any((v) => moved('$v') != '$v')) {
      await prefs.setStringList(key, [for (final v in value) moved('$v')]);
    }
  }
}
