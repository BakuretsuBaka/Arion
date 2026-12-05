import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Windows: registers arion: links (the "Open in Arion" button on shared
/// playlist pages) for this copy of Arion, for the current user only. The
/// installer does this too; this also covers the .zip. Runs again only when
/// Arion has moved.
Future<void> registerWindowsUrlScheme(SharedPreferences prefs) async {
  if (!Platform.isWindows) return;
  final exe = Platform.resolvedExecutable;
  if (prefs.getString('urlSchemeExe') == exe) return;
  const key = r'HKCU\Software\Classes\arion';
  try {
    for (final args in [
      ['add', key, '/ve', '/d', 'URL:Arion', '/f'],
      ['add', key, '/v', 'URL Protocol', '/d', '', '/f'],
      ['add', '$key\\DefaultIcon', '/ve', '/d', '"$exe",0', '/f'],
      ['add', '$key\\shell\\open\\command', '/ve', '/d', '"$exe" "%1"', '/f'],
    ]) {
      final r = await Process.run('reg', args);
      if (r.exitCode != 0) throw Exception(r.stderr);
    }
    await prefs.setString('urlSchemeExe', exe);
  } catch (e) {
    debugPrint('Could not register arion: links: $e');
  }
}
