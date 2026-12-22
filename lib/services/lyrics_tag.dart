import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Puts [text] into an MP3's ID3 tag or a FLAC's comments, leaving everything
/// else as it is: the tag library can read lyrics there but not write them.
/// False when the file is laid out in a way that isn't handled.
bool putLyrics(File file, String text) {
  final bytes = file.readAsBytesSync();
  final flac = bytes.length > 8 && String.fromCharCodes(bytes, 0, 4) == 'fLaC';
  final out = flac ? _flac(bytes, text) : _id3(bytes, text);
  if (out == null) return false;
  file.writeAsBytesSync(out);
  return true;
}

/// An ID3v2.4 tag, the kind Arion's tag writer makes. An untagged file gets one.
Uint8List? _id3(Uint8List bytes, String text) {
  int syncsafe(int at) => bytes[at] << 21 | bytes[at + 1] << 14 | bytes[at + 2] << 7 | bytes[at + 3];
  List<int> packed(int n) => [n >> 21 & 0x7f, n >> 14 & 0x7f, n >> 7 & 0x7f, n & 0x7f];
  final frames = BytesBuilder();
  var audio = 0;
  if (bytes.length >= 10 && String.fromCharCodes(bytes, 0, 3) == 'ID3') {
    // Another version, or a tag with extras (unsynchronised, footer, …).
    if (bytes[3] != 4 || bytes[5] != 0) return null;
    audio = 10 + syncsafe(6);
    if (audio > bytes.length) return null;
    var at = 10;
    while (at + 10 <= audio && bytes[at] != 0) {
      final end = at + 10 + syncsafe(at + 4);
      if (end > audio) return null;
      if (String.fromCharCodes(bytes, at, at + 4) != 'USLT') frames.add(Uint8List.sublistView(bytes, at, end));
      at = end;
    }
  }
  // UTF-8, no particular language, no description.
  final body = [3, ...'XXX'.codeUnits, 0, ...utf8.encode(text)];
  frames
    ..add('USLT'.codeUnits)
    ..add(packed(body.length))
    ..add([0, 0])
    ..add(body);
  final tag = frames.takeBytes();
  return (BytesBuilder()
        ..add('ID3'.codeUnits)
        ..add([4, 0, 0])
        ..add(packed(tag.length))
        ..add(tag)
        ..add(Uint8List.sublistView(bytes, audio)))
      .takeBytes();
}

Uint8List? _flac(Uint8List bytes, String text) {
  final blocks = <(int, Uint8List)>[];
  var at = 4;
  var last = false;
  while (!last) {
    if (at + 4 > bytes.length) return null;
    last = bytes[at] & 0x80 != 0;
    final length = bytes[at + 1] << 16 | bytes[at + 2] << 8 | bytes[at + 3];
    if (at + 4 + length > bytes.length) return null;
    blocks.add((bytes[at] & 0x7f, Uint8List.sublistView(bytes, at + 4, at + 4 + length)));
    at += 4 + length;
  }
  if (blocks.isEmpty) return null;

  Uint8List le(int n) => Uint8List(4)..buffer.asByteData().setUint32(0, n, Endian.little);
  var vendor = Uint8List(0);
  final comments = <Uint8List>[];
  final index = blocks.indexWhere((b) => b.$1 == 4);
  if (index >= 0) {
    final data = blocks[index].$2;
    final view = ByteData.sublistView(data);
    var from = 0;
    Uint8List next() {
      final length = view.getUint32(from, Endian.little);
      final part = Uint8List.sublistView(data, from + 4, from + 4 + length);
      from += 4 + length;
      return part;
    }

    vendor = next();
    final count = view.getUint32(from, Endian.little);
    from += 4;
    for (var i = 0; i < count; i++) {
      final comment = next();
      final name = String.fromCharCodes(comment.take(7)).toUpperCase();
      if (name != 'LYRICS=') comments.add(comment);
    }
  }
  comments.add(utf8.encode('LYRICS=$text'));
  final block = BytesBuilder()
    ..add(le(vendor.length))
    ..add(vendor)
    ..add(le(comments.length));
  for (final c in comments) {
    block
      ..add(le(c.length))
      ..add(c);
  }
  final written = (4, block.takeBytes());
  if (written.$2.length >= 1 << 24) return null;
  // The stream's own description has to stay first.
  index >= 0 ? blocks[index] = written : blocks.insert(1, written);

  final out = BytesBuilder()..add(Uint8List.sublistView(bytes, 0, 4));
  for (var i = 0; i < blocks.length; i++) {
    final (type, data) = blocks[i];
    out
      ..addByte(type | (i == blocks.length - 1 ? 0x80 : 0))
      ..add([data.length >> 16 & 0xff, data.length >> 8 & 0xff, data.length & 0xff])
      ..add(data);
  }
  out.add(Uint8List.sublistView(bytes, at));
  return out.takeBytes();
}
