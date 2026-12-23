import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/track.dart';
import 'library.dart';
import 'user_library.dart';

/// Keeps a copy of the files you like that are outside your music folders, so
/// deleting the original doesn't lose them. Off unless turned on.
class LikedCopies {
  LikedCopies({
    required this.user,
    required this.library,
    required this.enabled,
    required this.folders,
    required this.keepIn,
    required this.skip,
    this.onCopied,
  });

  final UserLibrary user;
  final LibraryService library;
  final bool Function() enabled;

  /// Your music folders, where a file is kept already.
  final List<String> Function() folders;

  /// Where the copies go.
  final String Function() keepIn;

  /// A folder whose files are looked after by something else (a Jam's).
  final String skip;

  /// The song [oldId] is now this copy.
  final void Function(String oldId, Track copy)? onCopied;

  Future<void> _queue = Future.value();

  /// Copies those of [liked] that need it, one after another.
  Future<void> keep(List<Track> liked) {
    if (!enabled()) return _queue;
    // A job that failed must not hold up the ones after it.
    return _queue = _queue.then((_) => _keep(liked)).catchError((Object e) {
      debugPrint('Could not copy liked files: ${e.runtimeType}');
    });
  }

  Future<void> _keep(List<Track> liked) async {
    var copied = false;
    for (final t in liked) {
      final path = t.path;
      if (!t.isLocal || t.openedFile != null || path == null) continue;
      if ([...folders(), skip].any((root) => root.isNotEmpty && p.isWithin(root, path))) continue;
      File? part, unused;
      try {
        final original = File(path);
        if (!await original.exists()) continue;
        final folder = keepIn();
        await Directory(folder).create(recursive: true);
        var copy = File(p.join(folder, p.basename(path)));
        for (var n = 2; await copy.exists(); n++) {
          copy = File(p.join(folder, '${p.basenameWithoutExtension(path)} ($n)${p.extension(path)}'));
        }
        // Under another name until it is whole, so a scan doesn't list half of it.
        part = await original.copy('${copy.path}.part');
        await part.rename(copy.path);
        unused = copy;
        final digest = await LibraryService.fileDigest(copy.path);
        final next = await library.readOpenedFile(copy.path);
        // Unliked meanwhile, or not readable: no copy is left behind.
        if (next == null || !user.isLiked(t)) {
          await copy.delete();
          continue;
        }
        user.moveFile(t.id, next, digest: digest);
        unused = null;
        copied = true;
        onCopied?.call(t.id, next);
      } catch (error) {
        debugPrint('Could not copy a liked file: ${error.runtimeType}');
        for (final left in [part, unused]) {
          try {
            await left?.delete();
          } on FileSystemException {
            // Already renamed or never made.
          }
        }
      }
    }
    if (copied) await library.scan([...folders()]);
  }
}
