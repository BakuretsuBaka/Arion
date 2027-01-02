import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import 'library.dart' show audioExtensions;
import 'lyrics.dart';

/// The `.lrc` files Arion puts next to its downloads. Each starts with
/// [_mine], so only those are ever moved or deleted with their song.
const _mine = '[re:Arion]';

/// "[01:02.34] words", one line each.
String lrcText(List<LyricLine> lines, {bool precise = false}) {
  String two(int n) => '$n'.padLeft(2, '0');
  return [
    for (final l in lines)
      '[${two(l.time.inMinutes)}:${two(l.time.inSeconds % 60)}.${precise ? (l.time.inMilliseconds % 1000).toString().padLeft(3, '0') : two(l.time.inMilliseconds % 1000 ~/ 10)}]${l.text}',
  ].join('\n');
}

File _beside(String audio) => File(p.setExtension(audio, '.lrc'));

/// Another song beside [audio] with the same name but for its ending, which
/// one `.lrc` can't be told apart for.
bool _shared(String audio) {
  try {
    return File(audio).parent.listSync().any(_twinOf(audio));
  } on FileSystemException {
    return false;
  }
}

/// [_shared] without holding up the screen: a folder can hold thousands.
Future<bool> _sharedNow(String audio) async {
  try {
    return await File(audio).parent.list().any(_twinOf(audio));
  } on FileSystemException {
    return false;
  }
}

bool Function(FileSystemEntity) _twinOf(String audio) {
  final stem = p.basenameWithoutExtension(audio).toLowerCase();
  return (e) =>
      e is File &&
      audioExtensions.contains(p.extension(e.path).toLowerCase()) &&
      p.basenameWithoutExtension(e.path).toLowerCase() == stem &&
      !p.equals(e.path, audio);
}

bool _isMine(File file) {
  try {
    if (!file.existsSync()) return false;
    final open = file.openSync();
    try {
      return String.fromCharCodes(open.readSync(_mine.length)) == _mine;
    } finally {
      open.closeSync();
    }
  } on FileSystemException {
    return false;
  }
}

/// Writes the timed lyrics next to [audio], unless a file is already there.
Future<void> writeLrc(String audio, List<LyricLine> lines) async {
  final file = _beside(audio);
  try {
    if (await file.exists() || !await File(audio).exists() || await _sharedNow(audio)) return;
    await file.writeAsString('$_mine\n${lrcText(lines)}\n');
  } on FileSystemException catch (e) {
    debugPrint('Could not write lyrics beside a song: ${e.osError?.errorCode}');
  }
}

/// Takes Arion's own `.lrc` along when its song moves.
void moveLrc(String from, String to) {
  final file = _beside(from), there = _beside(to);
  try {
    if (_isMine(file) && !there.existsSync() && !_shared(from) && !_shared(to)) file.renameSync(there.path);
  } on FileSystemException catch (e) {
    debugPrint('Could not move lyrics with a song: ${e.osError?.errorCode}');
  }
}

/// Removes Arion's own `.lrc` when its song is deleted.
Future<void> deleteLrc(String audio) async {
  final file = _beside(audio);
  try {
    if (_isMine(file) && !await _sharedNow(audio)) await file.delete();
  } on FileSystemException catch (e) {
    debugPrint('Could not delete lyrics beside a song: ${e.osError?.errorCode}');
  }
}
