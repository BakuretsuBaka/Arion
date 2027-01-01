import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// Serializes changes to an on-disk snapshot. Readers see a complete old or
/// new file, even if the app stops partway through writing the replacement.
class SnapshotWriter {
  Future<void> _pending = Future.value();

  Future<void> save(File file, String contents) =>
      _enqueue(() => _write(file, contents));

  Future<void> saveJson(
    File file,
    Object snapshot, {
    bool background = false,
  }) => _enqueue(() async {
    final contents = background
        ? await _encodeInBackground(snapshot)
        : jsonEncode(snapshot);
    await _write(file, contents);
  });

  /// Completes when every write queued so far has finished.
  Future<void> get idle => _pending;

  final _failed = <String>{};

  /// False while the last write of some file failed (a full disk, a folder
  /// that went away): its newest contents aren't on disk.
  bool get healthy => _failed.isEmpty;

  bool failed(File file) => _failed.contains(file.path);

  final _latest = <String, _PendingSnapshot>{};

  /// Coalesces updates waiting behind an in-flight write.
  Future<void> saveLatestJson(
    File file,
    Object snapshot, {
    bool background = false,
  }) {
    final existing = _latest[file.path];
    if (existing != null) {
      existing.value = snapshot;
      existing.background = background;
      return existing.completion;
    }
    final pending = _PendingSnapshot(snapshot, background);
    _latest[file.path] = pending;
    pending.completion = _enqueue(() async {
      if (identical(_latest[file.path], pending)) _latest.remove(file.path);
      final value = pending.value;
      final contents = pending.background
          ? await _encodeInBackground(value)
          : jsonEncode(value);
      await _write(file, contents);
    });
    return pending.completion;
  }

  Future<void> _write(File file, String contents) async {
    try {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(contents, flush: true);
      await temporary.rename(file.path);
      _failed.remove(file.path);
    } on FileSystemException {
      _failed.add(file.path);
      rethrow;
    }
  }

  Future<void> remove(File file) {
    _latest.remove(file.path);
    return _enqueue(() async {
      if (await file.exists()) await file.delete();
    });
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _pending.then((_) async {
      try {
        await operation();
      } on FileSystemException catch (error) {
        debugPrint(
          'Could not update saved app state: ${error.osError?.message ?? error.message}',
        );
      }
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

class _PendingSnapshot {
  _PendingSnapshot(this.value, this.background);
  Object value;
  bool background;
  late Future<void> completion;
}

/// Set where saved files name paths that have since moved and couldn't be
/// rewritten yet (see ios_container.dart): puts them right as they're read.
String Function(String contents)? movedPaths;

/// A saved file's text as it should be read.
String savedText(String contents) => movedPaths?.call(contents) ?? contents;

Future<Map<String, dynamic>> readJsonMap(File file) async =>
    decodeJsonMap(savedText(await file.readAsString()));

/// Moves a saved file that can't be read out of the way, as
/// `name-time.damaged.json`, so that saving anew doesn't replace it.
Future<void> setAsideDamaged(File file) async {
  try {
    if (!await file.exists()) return;
    final name = file.path.replaceFirst(RegExp(r'\.json$'), '');
    await file.rename('$name-${DateTime.now().millisecondsSinceEpoch}.damaged.json');
  } on FileSystemException catch (error) {
    debugPrint('Could not set a damaged file aside: ${error.osError?.errorCode}');
  }
}

/// Decodes a JSON object, off the UI thread when it's large.
Future<Map<String, dynamic>> decodeJsonMap(String contents) async {
  Map<String, dynamic> parse() => jsonDecode(contents) as Map<String, dynamic>;
  return contents.length < 65536 ? parse() : Isolate.run(parse);
}

Future<String> _encodeInBackground(Object value) =>
    Isolate.run(() => jsonEncode(value));
