import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import 'lyrics.dart';

/// The `.lrc` files Arion puts next to its downloads. Each starts with
/// [_mine], so only those are ever moved or deleted with their song.
const _mine = '[re:Arion]';

/// "[01:02.34] words", one line each.
String lrcText(List<LyricLine> lines) {
  String two(int n) => '$n'.padLeft(2, '0');
  return [
    for (final l in lines)
      '[${two(l.time.inMinutes)}:${two(l.time.inSeconds % 60)}.${two(l.time.inMilliseconds % 1000 ~/ 10)}]${l.text}',
  ].join('\n');
}

File _beside(String audio) => File(p.setExtension(audio, '.lrc'));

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
    if (await file.exists() || !await File(audio).exists()) return;
    await file.writeAsString('$_mine\n${lrcText(lines)}\n');
  } on FileSystemException catch (e) {
    debugPrint('Could not write lyrics beside a song: ${e.osError?.errorCode}');
  }
}

/// Takes Arion's own `.lrc` along when its song moves.
void moveLrc(String from, String to) {
  final file = _beside(from), there = _beside(to);
  try {
    if (_isMine(file) && !there.existsSync()) file.renameSync(there.path);
  } on FileSystemException catch (e) {
    debugPrint('Could not move lyrics with a song: ${e.osError?.errorCode}');
  }
}

/// Removes Arion's own `.lrc` when its song is deleted.
void deleteLrc(String audio) {
  final file = _beside(audio);
  try {
    if (_isMine(file)) file.deleteSync();
  } on FileSystemException catch (e) {
    debugPrint('Could not delete lyrics beside a song: ${e.osError?.errorCode}');
  }
}
