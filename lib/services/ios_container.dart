import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// iOS can move an app's folder when it is updated or installed again, and
/// what Arion saved names its files by their full paths. When [home] has not
/// been seen before, paths into any other app folder are written anew, before
/// anything reads them. Whichever folder it was: earlier builds did not always
/// record it.
///
/// Returns null once everything is rewritten. When something couldn't be, the
/// rewrite of a saved file's text, for reading it until a later start has.
Future<String Function(String path)?> followIosContainer({required String home, required Directory support, required SharedPreferences prefs}) async {
  if (prefs.getString('ios.container') == home) return null;
  // An app's folder is named anew each time, beside where the others were.
  final apps = p.posix.dirname(home).replaceFirst(RegExp('^/private'), '');
  final elsewhere = RegExp('(?:/private)?${RegExp.escape(apps)}/[^/"\\\\]+(?=[/"]|\$)');
  // Test builds looked for the folder in the wrong place and saved paths like
  // "./Documents/…", which lead nowhere.
  final lost = prefs.getString('ios.home') == '';
  String moved(String text, {required bool json}) {
    text = text.replaceAll(elsewhere, home);
    if (!lost) return text;
    for (final wrong in const ['./Documents/', '/Documents/']) {
      // As a path, and inside a local file's id.
      text = text.replaceAll('local:$wrong', 'local:$home/Documents/');
      if (json) {
        text = text.replaceAll('"$wrong', '"$home/Documents/');
      } else if (text.startsWith(wrong)) {
        text = '$home/Documents/${text.substring(wrong.length)}';
      }
    }
    return text;
  }

  final complete = await _rewrite(support, prefs, moved);
  // A full disk, say: the old marks stay, and the next start does the rest.
  if (!complete) return (contents) => moved(contents, json: true);
  await prefs.remove('ios.home');
  // Last, so that a start cut short does the rest next time.
  await prefs.setString('ios.container', home);
  return null;
}

/// Puts every setting and saved file through [moved]. False when a file that
/// may need it couldn't be read or written.
Future<bool> _rewrite(Directory support, SharedPreferences prefs, String Function(String text, {required bool json}) moved) async {
  var complete = true;
  if (support.existsSync()) {
    await for (final file in support.list(recursive: true, followLinks: false)) {
      // yt-dlp's own folder holds nothing of yours.
      if (file is! File || !file.path.endsWith('.json') || file.path.contains('/yt-dlp-py/')) continue;
      try {
        // Read as bytes: what isn't text fails apart from what can't be read.
        final text = utf8.decode(await file.readAsBytes());
        final changed = moved(text, json: true);
        if (changed == text) continue;
        // Whole or not at all: the library is among these.
        final next = File('${file.path}.moving');
        await next.writeAsString(changed, flush: true);
        await next.rename(file.path);
      } on FormatException {
        // Not text after all; left as it is.
      } on FileSystemException {
        complete = false;
      }
    }
  }
  for (final key in prefs.getKeys()) {
    final value = prefs.get(key);
    if (value is String && moved(value, json: false) != value) {
      await prefs.setString(key, moved(value, json: false));
    } else if (value is List && value.any((v) => moved('$v', json: false) != '$v')) {
      await prefs.setStringList(key, [for (final v in value) moved('$v', json: false)]);
    }
  }
  return complete;
}
