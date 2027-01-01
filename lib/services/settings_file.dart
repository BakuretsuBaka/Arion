import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// On Windows and Linux the settings are a file that is written in place. Cut
/// off half way (a crash, a power cut) it can't be read, and Arion would never
/// start again. Called before the settings are read: puts the last good ones
/// back, or starts without any. False when they had to be given up or put back.
Future<bool> checkSettingsFile(Directory support) async {
  final file = File(p.join(support.path, 'shared_preferences.json'));
  final good = File('${file.path}.good');
  try {
    if (!await file.exists()) return true;
    if (await _readable(file)) {
      await file.copy('${good.path}.tmp');
      await File('${good.path}.tmp').rename(good.path);
      return true;
    }
    await file.rename('${file.path}.damaged');
    if (await _readable(good)) await good.copy(file.path);
  } on FileSystemException catch (error) {
    debugPrint('Could not check the settings file: ${error.osError?.errorCode}');
  }
  return false;
}

Future<bool> _readable(File file) async {
  try {
    return jsonDecode(await file.readAsString()) is Map;
  } catch (_) {
    return false;
  }
}
