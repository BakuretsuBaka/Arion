import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// A digest of a file's sound alone, so that new tags or a new cover don't
/// change it and another recording does. Null for formats where the two can't
/// be told apart cheaply (Ogg and others rewrite their audio pages with tags).
Future<String?> audioDigest(File file) async {
  final input = await file.open();
  final List<(int, int)> parts;
  try {
    parts = await _sound(input, await input.length(), p.extension(file.path).toLowerCase());
  } finally {
    await input.close();
  }
  if (parts.isEmpty) return null;
  Stream<List<int>> bytes() async* {
    for (final (from, to) in parts) {
      yield* file.openRead(from, to);
    }
  }

  return (await sha256.bind(bytes()).first).toString();
}

Future<Uint8List> _read(RandomAccessFile f, int at, int length) async {
  await f.setPosition(at);
  return f.read(length);
}

int _big(Uint8List b, int at) => ByteData.sublistView(b).getUint32(at);
int _little(Uint8List b, int at) => ByteData.sublistView(b).getUint32(at, Endian.little);
bool _is(Uint8List b, int at, String text) =>
    b.length >= at + text.length && String.fromCharCodes(b, at, at + text.length) == text;

/// Where the audio is, as (start, end) pairs.
Future<List<(int, int)>> _sound(RandomAccessFile f, int length, String ext) async {
  switch (ext) {
    case '.mp3' || '.aac' || '.flac':
      var start = 0;
      for (;;) {
        final head = await _read(f, start, 10);
        if (head.length < 10 || !_is(head, 0, 'ID3')) break;
        final size = head.sublist(6, 10).fold(0, (n, byte) => n << 7 | byte & 0x7f);
        start += 10 + size + (head[5] & 0x10 != 0 ? 10 : 0);
      }
      if (ext == '.flac') {
        if (!_is(await _read(f, start, 4), 0, 'fLaC')) return const [];
        start += 4;
        for (;;) {
          final block = await _read(f, start, 4);
          if (block.length < 4) return const [];
          start += 4 + (block[1] << 16 | block[2] << 8 | block[3]);
          if (block[0] & 0x80 != 0) break;
        }
      }
      var end = length;
      if (end - 128 >= start && _is(await _read(f, end - 128, 3), 0, 'TAG')) end -= 128;
      if (end - 32 >= start) {
        final foot = await _read(f, end - 32, 32);
        if (_is(foot, 0, 'APETAGEX')) end -= _little(foot, 12) + (_little(foot, 20) & 0x80000000 != 0 ? 32 : 0);
      }
      // Only what really starts as audio does: anything else is left alone.
      if (ext != '.flac') {
        final first = await _read(f, start, 2);
        if (first.length < 2 || first[0] != 0xff || first[1] & 0xe0 != 0xe0) return const [];
      }
      return start < end ? [(start, end)] : const [];
    case '.m4a' || '.m4b' || '.mp4':
      final found = <(int, int)>[];
      for (var at = 0; at + 8 <= length;) {
        final head = await _read(f, at, 16);
        var size = _big(head, 0), header = 8;
        if (size == 1 && head.length == 16) {
          size = _big(head, 8) * 0x100000000 + _big(head, 12);
          header = 16;
        } else if (size == 0) {
          size = length - at;
        }
        if (size < header || at + size > length) return const [];
        if (_is(head, 4, 'mdat')) found.add((at + header, at + size));
        at += size;
      }
      return found;
    case '.wav':
      // The samples, and the format that says how they play.
      final found = <(int, int)>[];
      var samples = false;
      for (var at = 12; at + 8 <= length;) {
        final head = await _read(f, at, 8);
        final size = _little(head, 4);
        if (_is(head, 0, 'fmt ') || _is(head, 0, 'data')) {
          found.add((at + 8, (at + 8 + size).clamp(at + 8, length)));
          samples = samples || _is(head, 0, 'data');
        }
        at += 8 + size + (size & 1);
      }
      return samples ? found : const [];
  }
  return const [];
}
