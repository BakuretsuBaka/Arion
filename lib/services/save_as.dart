import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Asks where to save, and copies [file] there a piece at a time: the picker's
/// own way takes the whole file in memory. False when you close the dialog.
///
/// [file] must not be the user's own: on computers the chosen file is emptied
/// before it is copied.
Future<bool> saveFileAs(String file, {required String name, required String title, @visibleForTesting bool? android}) async {
  if (android ?? Platform.isAndroid) {
    return await const MethodChannel('arion/save').invokeMethod<bool>('save', {'path': file, 'name': name}) ?? false;
  }
  final chosen = await FilePicker.saveFile(dialogTitle: title, fileName: name, bytes: Uint8List(0));
  if (chosen == null) return false;
  final target = File(chosen.toFilePath());
  try {
    await File(file).copy(target.path);
  } catch (_) {
    // No empty or half file is left behind.
    if (await target.exists()) await target.delete();
    rethrow;
  }
  return true;
}
