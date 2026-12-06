import 'dart:io';

import 'package:flutter/foundation.dart';

/// Serializes changes to an on-disk snapshot. Readers see a complete old or
/// new file, even if the app stops partway through writing the replacement.
class SnapshotWriter {
  Future<void> _pending = Future.value();

  Future<void> save(File file, String contents) => _enqueue(() async {
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(file.path);
  });

  Future<void> remove(File file) => _enqueue(() async {
    if (await file.exists()) await file.delete();
  });

  Future<void> _enqueue(Future<void> Function() operation) {
    _pending = _pending.then((_) async {
      try {
        await operation();
      } on FileSystemException catch (error) {
        debugPrint(
          'Could not update saved app state: ${error.osError?.message ?? error.message}',
        );
      }
    });
    return _pending;
  }
}
