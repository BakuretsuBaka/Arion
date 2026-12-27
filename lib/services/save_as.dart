import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'share_origin.dart';

/// Asks where to save, and copies [file] there a piece at a time. False when
/// you close the dialog. A file already there is only replaced by a whole copy.
Future<bool> saveFileAs(String file, {required String name, @visibleForTesting bool? android, @visibleForTesting bool? ios}) async {
  if (android ?? Platform.isAndroid) {
    return await const MethodChannel('arion/save').invokeMethod<bool>('save', {'path': file, 'name': name}) ?? false;
  }
  // iOS has no "save as": the share sheet has "Save to Files".
  if (ios ?? (android == null && Platform.isIOS)) {
    final result = await SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, files: [XFile(file)], fileNameOverrides: [name]));
    return result.status == ShareResultStatus.success;
  }
  // Only asks for the place: the other picker writes there itself, emptying a
  // file you meant to replace before there is anything to put in it.
  final type = p.extension(name).replaceFirst('.', '');
  final chosen = await FileSelectorPlatform.instance.getSaveLocation(
    // The type, so that a name typed without its ending still gets one.
    acceptedTypeGroups: [if (type.isNotEmpty) XTypeGroup(label: type.toUpperCase(), extensions: [type])],
    options: SaveDialogOptions(suggestedName: name),
  );
  if (chosen == null) return false;
  // Beside it, so that the last step is a rename.
  final part = File(p.join(p.dirname(chosen.path), '.arion-save-${DateTime.now().microsecondsSinceEpoch}.part'));
  try {
    await File(file).copy(part.path);
    await part.rename(chosen.path);
  } catch (_) {
    if (await part.exists()) await part.delete();
    rethrow;
  }
  return true;
}
