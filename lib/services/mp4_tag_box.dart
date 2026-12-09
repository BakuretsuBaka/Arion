import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The tag writer can only fill an MP4's tag list (moov/udta/meta/ilst), not
/// create one, and many downloaded .m4a files have none. This adds an empty
/// list. Files it can't change safely are left as they are.
void ensureMp4TagBox(File file) {
  final bytes = file.readAsBytesSync();
  if (bytes.length < 12 || latin1.decode(bytes.sublist(4, 8)) != 'ftyp') return;
  final top = _boxes(bytes, 0, bytes.length);
  if (top == null) return;
  final moov = _find(top, 'moov');
  // Two rare layouts store absolute positions that would need moving too.
  if (moov == null || _find(top, 'mfra') != null || _hasAbsoluteFragments(bytes, top)) return;

  final udta = _child(bytes, moov, 'udta');
  final meta = udta == null ? null : _child(bytes, udta, 'meta');
  if (meta != null && _child(bytes, meta, 'ilst') != null) return;

  final ilst = _box('ilst', const []);
  final hdlr = _box('hdlr', [...List.filled(8, 0), ...latin1.encode('mdirappl'), ...List.filled(9, 0)]);
  final newMeta = _box('meta', [0, 0, 0, 0, ...hdlr, ...ilst]);
  // What is missing, and the boxes that grow around it, outermost first.
  final (added, parents) = udta == null
      ? (_box('udta', newMeta), [moov])
      : meta == null
      ? (newMeta, [moov, udta])
      : (ilst, [moov, udta, meta]);

  final data = ByteData.sublistView(bytes);
  // Audio stored after moov moves along: so must the positions pointing to it.
  if (!_shiftChunkOffsets(bytes, data, moov, added.length)) return;
  for (final box in parents) {
    data.setUint32(box.start, box.size + added.length);
  }
  final at = parents.last.end;
  file.writeAsBytesSync(
    (BytesBuilder(copy: false)
          ..add(Uint8List.sublistView(bytes, 0, at))
          ..add(added)
          ..add(Uint8List.sublistView(bytes, at)))
        .takeBytes(),
    flush: true,
  );
}

typedef _Box = ({String type, int start, int size, int end});

/// The boxes between [from] and [to]; null if they don't add up.
List<_Box>? _boxes(Uint8List bytes, int from, int to) {
  final data = ByteData.sublistView(bytes);
  final out = <_Box>[];
  var at = from;
  while (at + 8 <= to) {
    final size = data.getUint32(at);
    if (size < 8 || at + size > to) return null;
    out.add((type: latin1.decode(bytes.sublist(at + 4, at + 8)), start: at, size: size, end: at + size));
    at += size;
  }
  return at == to ? out : null;
}

_Box? _find(List<_Box> boxes, String type) {
  for (final box in boxes) {
    if (box.type == type) return box;
  }
  return null;
}

_Box? _child(Uint8List bytes, _Box parent, String type) {
  // "meta" usually has four bytes of version and flags before its children.
  var from = parent.start + 8;
  if (parent.type == 'meta' && parent.size >= 12 && ByteData.sublistView(bytes).getUint32(from) == 0) from += 4;
  return _find(_boxes(bytes, from, parent.end) ?? const [], type);
}

bool _hasAbsoluteFragments(Uint8List bytes, List<_Box> top) {
  for (final moof in top.where((b) => b.type == 'moof')) {
    for (final traf in (_boxes(bytes, moof.start + 8, moof.end) ?? const <_Box>[]).where((b) => b.type == 'traf')) {
      final tfhd = _child(bytes, traf, 'tfhd');
      // Flag 1: a base position counted from the start of the file.
      if (tfhd == null || bytes[tfhd.start + 11] & 1 != 0) return true;
    }
  }
  return false;
}

bool _shiftChunkOffsets(Uint8List bytes, ByteData data, _Box moov, int by) {
  for (final trak in (_boxes(bytes, moov.start + 8, moov.end) ?? const <_Box>[]).where((b) => b.type == 'trak')) {
    var box = trak;
    for (final type in const ['mdia', 'minf', 'stbl']) {
      final next = _child(bytes, box, type);
      if (next == null) return false;
      box = next;
    }
    for (final table in _boxes(bytes, box.start + 8, box.end) ?? const <_Box>[]) {
      final width = switch (table.type) {
        'stco' => 4,
        'co64' => 8,
        _ => 0,
      };
      if (width == 0) continue;
      final count = data.getUint32(table.start + 12);
      if (16 + count * width != table.size) return false;
      for (var i = 0; i < count; i++) {
        final at = table.start + 16 + i * width;
        final offset = width == 4 ? data.getUint32(at) : data.getUint64(at);
        if (offset < moov.end) continue;
        width == 4 ? data.setUint32(at, offset + by) : data.setUint64(at, offset + by);
      }
    }
  }
  return true;
}

Uint8List _box(String type, List<int> payload) {
  final out = Uint8List(8 + payload.length);
  ByteData.sublistView(out).setUint32(0, out.length);
  out.setAll(4, latin1.encode(type));
  out.setAll(8, payload);
  return out;
}
