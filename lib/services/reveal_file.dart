import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Shows [path] in the system's file manager, selected where it can be.
Future<void> revealFile(String path) async {
  try {
    if (Platform.isMacOS) {
      await Process.run('open', ['-R', path]);
    } else if (Platform.isWindows) {
      // The comma stands alone, or a path with spaces opens the wrong folder.
      await Process.run('explorer.exe', ['/select,', p.windows.normalize(path)]);
    } else if (Platform.isLinux) {
      final shown = await Process.run('dbus-send', [
        '--session', '--print-reply', '--dest=org.freedesktop.FileManager1',
        '/org/freedesktop/FileManager1', 'org.freedesktop.FileManager1.ShowItems',
        'array:string:${Uri.file(path).toString().replaceAll(',', '%2C')}', 'string:',
      ]);
      if (shown.exitCode != 0) await Process.run('xdg-open', [p.dirname(path)]);
    }
  } on ProcessException catch (error) {
    debugPrint('Could not show the file: ${error.errorCode}');
  }
}
