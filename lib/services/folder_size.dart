import 'dart:io';

/// Total size of the files directly in [dir], read without blocking the UI.
Future<int> folderSize(Directory dir) async {
  var total = 0;
  try {
    await for (final f in dir.list(followLinks: false)) {
      if (f is File) {
        try {
          total += await f.length();
        } on FileSystemException {
          // Removed while counting.
        }
      }
    }
  } on FileSystemException {
    // No folder: nothing cached.
  }
  return total;
}

/// Deletes the files directly in [dir]; returns the bytes freed.
Future<int> clearFolder(Directory dir) async {
  var freed = 0;
  try {
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File) continue;
      try {
        final size = await f.length();
        await f.delete();
        freed += size;
      } on FileSystemException {
        // In use or already gone; it's only a cache.
      }
    }
  } on FileSystemException {
    // No folder.
  }
  return freed;
}
