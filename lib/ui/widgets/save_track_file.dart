import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/errors.dart';
import '../../core/remix.dart';
import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/save_as.dart';
import '../../services/downloads.dart';
import '../../services/export_track_identity.dart';
import '../../services/mp4_defragment.dart';
import '../../services/recording_length.dart';
import '../../services/remix_render.dart';
import '../../services/user_library.dart';

/// "Save file as…": hands the song's audio file over to a place the user picks
/// in the system's save dialog (the file picker on Android). A song that isn't on this device is
/// fetched first, without adding it to the library.
Future<void> saveTrackFileAs(BuildContext context, Track track) async {
  final user = context.read<UserLibrary>();
  final downloads = context.read<DownloadService>();
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) => _say(messenger, text);

  // A remix is rendered from its original.
  if (track.remix case final remix?) {
    return _saveRemix(context, track, user.sourceOf(track), remix.fx);
  }

  Directory? staging;
  try {
    var source = user.downloadedPath(track);
    final downloaded = source != null && await File(source).exists();
    if (!downloaded) say(tr('Getting “{0}”…', [track.title]));
    staging = await Directory.systemTemp.createTemp('arion-save-');
    // The copy that leaves Arion carries the song's details. A download from
    // an earlier version may lack some, so it is copied and completed too.
    source = downloaded
        ? (await File(source).copy(p.join(staging.path, p.basename(source)))).path
        : (await downloads.fetchCopy(track, staging)).path;
    source = await finishAudioFile(source);
    await downloads.tagFile(track, source);
    if (!track.isLocal) await ExportTrackIdentity.write(source, track.id);
    var extension = p.extension(source);
    if (track.origin == TrackOrigin.saavn && extension == '.mp4') extension = '.m4a';
    await _handOver(track, source, '${track.artist} - ${track.title}', extension, say);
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

/// The row or page it was asked from may be gone by then.
void _say(ScaffoldMessengerState messenger, String text) {
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
}

/// Whether a remix made from [source] can be written into a file here.
bool canSaveRemix(UserLibrary user, Track source, {required bool offline}) {
  if (!RemixRender.available) return false;
  if (source.isLocal) return source.path != null && File(source.path!).existsSync();
  return user.downloadedPath(source) != null || (!offline && source.isDownloadable);
}

Future<void> _saveRemix(BuildContext context, Track track, Track original, RemixFx fx) async {
  final user = context.read<UserLibrary>();
  final downloads = context.read<DownloadService>();
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) => _say(messenger, text);

  Directory? staging;
  try {
    say(tr('Getting “{0}”…', [track.title]));
    staging = await Directory.systemTemp.createTemp('arion-save-');
    var input = original.isLocal ? original.path : user.downloadedPath(original);
    if (input == null || !await File(input).exists() || (!original.isLocal && !await fileFits(input, original.duration))) {
      // The recording the remix was made from, as it plays: not another version.
      input = await finishAudioFile((await downloads.fetchCopy(original, staging, exact: true)).path);
    }
    final output = p.join(staging.path, 'remix.flac');
    await RemixRender.render(input, output, fx);
    await downloads.tagFile(track, output);
    // Named apart from the original, when the remix kept its title.
    final same = track.title == original.title && track.artist == original.artist;
    await _handOver(track, output, '${track.artist} - ${track.title}${same ? ' (Remix)' : ''}', '.flac', say);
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

/// The system's save dialog for [file].
Future<void> _handOver(Track track, String file, String name, String extension, void Function(String) say) async {
  final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  final saved = await saveFileAs(file, name: '$safe$extension');
  if (saved) say(tr('Saved “{0}”', [track.title]));
}
