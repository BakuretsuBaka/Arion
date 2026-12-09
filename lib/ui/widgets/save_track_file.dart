import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/errors.dart';
import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/downloads.dart';
import '../../services/user_library.dart';
import 'track_actions.dart' show toast;

/// "Save file as…": hands the song's audio file over to a place the user picks
/// in the system's save dialog (the file picker on Android). A song that isn't on this device is
/// fetched first, without adding it to the library.
Future<void> saveTrackFileAs(BuildContext context, Track track) async {
  final user = context.read<UserLibrary>();
  final downloads = context.read<DownloadService>();
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) {
    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    toast(context, text);
  }

  Directory? staging;
  try {
    var source = user.downloadedPath(track);
    if (source == null || !await File(source).exists()) {
      say(tr('Getting “{0}”…', [track.title]));
      staging = await Directory.systemTemp.createTemp('arion-save-');
      source = (await downloads.fetchCopy(track, staging)).path;
    }
    final extension = p.extension(source);
    final name = '${track.artist} - ${track.title}'
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    final saved = await FilePicker.saveFile(
      dialogTitle: tr('Save “{0}”', [track.title]),
      fileName: '$name$extension',
      bytes: await File(source).readAsBytes(),
    );
    if (saved != null) say(tr('Saved “{0}”', [track.title]));
  } catch (e) {
    say(tr('Couldn’t save the file: {0}', [friendlyError(e)]));
  } finally {
    try {
      await staging?.delete(recursive: true);
    } on FileSystemException {
      // A leftover temporary folder is harmless.
    }
  }
}
