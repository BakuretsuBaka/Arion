import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// YouTube and SoundCloud audio arrives as fragmented MP4: many small pieces,
/// sometimes without a total length. Arion plays that, but Apple's Music app
/// and some players don't. This rewrites such a file as an ordinary M4A. The
/// audio is copied as it is, and so are the tags.
///
/// Rewrites [path], or with [to] writes the ordinary file there and leaves
/// [path] as it is. Returns true if it did. Anything unusual is left alone, and
/// it never throws.
Future<bool> defragmentMp4(String path, {String? to}) async {
  if (!RegExp(r'\.(m4a|mp4)$', caseSensitive: false).hasMatch(path)) return false;
  try {
    if (!await _isFragmented(File(path))) return false;
    return await Isolate.run(() => _rewrite(path, to));
  } catch (_) {
    return false; // cut short, damaged or not readable
  }
}

/// Reads only the box headers, so ordinary files cost next to nothing.
Future<bool> _isFragmented(File file) async {
  final f = await file.open();
  try {
    final length = await f.length();
    for (var at = 0; at + 8 <= length;) {
      await f.setPosition(at);
      final head = await f.read(16);
      final data = ByteData.sublistView(head);
      var size = data.getUint32(0);
      if (size == 1 && head.length == 16) size = data.getUint64(8);
      if (String.fromCharCodes(head, 4, 8) == 'moof') return true;
      if (size < 8) break;
      at += size;
    }
    return false;
  } finally {
    await f.close();
  }
}

bool _rewrite(String path, String? to) {
  final file = File(path);
  final out = remux(file.readAsBytesSync());
  if (out == null) return false;
  if (to != null) {
    File(to).writeAsBytesSync(out, flush: true);
    return true;
  }
  final modified = file.lastModifiedSync();
  final part = File('$path.part')..writeAsBytesSync(out, flush: true);
  part.renameSync(path);
  File(path).setLastModifiedSync(modified);
  return true;
}

class _Box {
  _Box(this.type, this.start, this.body, this.end);
  final String type;
  final int start, body, end;
}

List<_Box> _boxes(Uint8List b, int from, int to) {
  final data = ByteData.sublistView(b);
  final out = <_Box>[];
  for (var at = from; at + 8 <= to;) {
    var size = data.getUint32(at), header = 8;
    if (size == 1) {
      size = data.getUint64(at + 8);
      header = 16;
    } else if (size == 0) {
      size = to - at;
    }
    if (size < header || at + size > to) throw RangeError('box');
    out.add(_Box(String.fromCharCodes(b, at + 4, at + 8), at, at + header, at + size));
    at += size;
  }
  return out;
}

Uint8List _box(String type, List<List<int>> parts) {
  final size = parts.fold(8, (n, p) => n + p.length);
  final out = BytesBuilder(copy: false)
    ..add(_words([size]))
    ..add(type.codeUnits);
  for (final part in parts) {
    out.add(part);
  }
  return out.takeBytes();
}

Uint8List _words(List<int> values) {
  final data = ByteData(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    data.setUint32(i * 4, values[i]);
  }
  return data.buffer.asUint8List();
}

/// The ordinary MP4 for [bytes], or null if it isn't a fragmented file with a
/// single track that can safely be converted.
Uint8List? remux(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final top = _boxes(bytes, 0, bytes.length);
  final moov = top.where((b) => b.type == 'moov').firstOrNull;
  if (moov == null || !top.any((b) => b.type == 'moof')) return null;

  List<_Box> inside(_Box b) => _boxes(bytes, b.body, b.end);
  _Box? child(_Box? b, String type) => b == null ? null : inside(b).where((c) => c.type == type).firstOrNull;
  Uint8List raw(_Box b) => Uint8List.sublistView(bytes, b.start, b.end);

  final traks = inside(moov).where((b) => b.type == 'trak').toList();
  if (traks.length != 1) return null;
  final trak = traks.single;
  final mdia = child(trak, 'mdia'), minf = child(mdia, 'minf'), stbl = child(minf, 'stbl');
  final tkhd = child(trak, 'tkhd'), mdhd = child(mdia, 'mdhd'), mvhd = child(moov, 'mvhd'), stsd = child(stbl, 'stsd');
  if (tkhd == null || mdhd == null || mvhd == null || stsd == null || minf == null) return null;
  // Songs already listed in the header would be lost.
  final listed = child(stbl, 'stsz');
  if (listed != null && data.getUint32(listed.body + 8) != 0) return null;

  var defaultDuration = 0, defaultSize = 0;
  if (child(child(moov, 'mvex'), 'trex') case final trex?) {
    defaultDuration = data.getUint32(trex.body + 12);
    defaultSize = data.getUint32(trex.body + 16);
  }

  final sizes = <int>[], durations = <int>[], chunkCounts = <int>[], chunkData = <Uint8List>[];
  for (final moof in top.where((b) => b.type == 'moof')) {
    var next = moof.start;
    for (final traf in inside(moof).where((b) => b.type == 'traf')) {
      final tfhd = child(traf, 'tfhd');
      if (tfhd == null) return null;
      final flags = data.getUint32(tfhd.body) & 0xffffff;
      var at = tfhd.body + 8, base = moof.start, duration = defaultDuration, size = defaultSize;
      if (flags & 0x1 != 0) {
        base = data.getUint64(at);
        at += 8;
      }
      if (flags & 0x2 != 0) {
        if (data.getUint32(at) != 1) return null;
        at += 4;
      }
      if (flags & 0x8 != 0) {
        duration = data.getUint32(at);
        at += 4;
      }
      if (flags & 0x10 != 0) size = data.getUint32(at);
      next = base;
      for (final trun in inside(traf).where((b) => b.type == 'trun')) {
        final f = data.getUint32(trun.body) & 0xffffff;
        final count = data.getUint32(trun.body + 4);
        var p = trun.body + 8, from = next;
        if (f & 0x1 != 0) {
          from = base + data.getInt32(p);
          p += 4;
        }
        if (f & 0x4 != 0) p += 4;
        var total = 0;
        for (var i = 0; i < count; i++) {
          var d = duration, s = size;
          if (f & 0x100 != 0) {
            d = data.getUint32(p);
            p += 4;
          }
          if (f & 0x200 != 0) {
            s = data.getUint32(p);
            p += 4;
          }
          if (f & 0x400 != 0) p += 4;
          if (f & 0x800 != 0) {
            if (data.getUint32(p) != 0) return null; // reordered frames: video
            p += 4;
          }
          if (s == 0) return null;
          sizes.add(s);
          durations.add(d);
          total += s;
        }
        if (from < 0 || from + total > bytes.length) throw RangeError('samples');
        if (count > 0) {
          chunkCounts.add(count);
          chunkData.add(Uint8List.sublistView(bytes, from, from + total));
        }
        next = from + total;
      }
    }
  }
  final total = durations.fold(0, (a, b) => a + b);
  if (sizes.isEmpty || total == 0) return null;

  int timescale(_Box b) => data.getUint32(b.body + (bytes[b.body] == 0 ? 12 : 20));
  final inMovie = (total * timescale(mvhd) / timescale(mdhd)).round();

  /// A copy of a header box with its duration filled in.
  Uint8List timed(_Box b, int value, int narrowAt, int wideAt) {
    final copy = Uint8List.fromList(raw(b));
    final view = ByteData.sublistView(copy), header = b.body - b.start;
    copy[header] == 0 ? view.setUint32(header + narrowAt, value) : view.setUint64(header + wideAt, value);
    return copy;
  }

  // The encoder's lead-in is skipped by an edit list; keep that, with a length.
  Uint8List? edits;
  if (child(child(trak, 'edts'), 'elst') case final elst? when data.getUint32(elst.body + 4) == 1) {
    final wide = bytes[elst.body] == 1;
    final start = wide ? data.getInt64(elst.body + 16) : data.getInt32(elst.body + 12);
    if (start > 0 && start < total) {
      final length = ((total - start) * timescale(mvhd) / timescale(mdhd)).round();
      edits = _box('edts', [_box('elst', [_words([0, 1, length, start, 0x00010000])])]);
    }
  }

  final times = <int>[];
  for (final d in durations) {
    if (times.isNotEmpty && times.last == d) {
      times[times.length - 2]++;
    } else {
      times.addAll([1, d]);
    }
  }
  final perChunk = <int>[];
  for (var i = 0; i < chunkCounts.length; i++) {
    if (perChunk.isEmpty || perChunk[perChunk.length - 2] != chunkCounts[i]) perChunk.addAll([i + 1, chunkCounts[i], 1]);
  }

  Uint8List header(List<int> offsets) {
    final table = _box('stbl', [
      raw(stsd),
      _box('stts', [_words([0, times.length ~/ 2, ...times])]),
      _box('stsc', [_words([0, perChunk.length ~/ 3, ...perChunk])]),
      _box('stsz', [_words([0, 0, sizes.length, ...sizes])]),
      _box('stco', [_words([0, offsets.length, ...offsets])]),
    ]);
    final newMinf = _box('minf', [for (final c in inside(minf)) c.type == 'stbl' ? table : raw(c)]);
    final newMdia = _box('mdia', [
      for (final c in inside(mdia!))
        c.type == 'mdhd' ? timed(c, total, 16, 24) : (c.type == 'minf' ? newMinf : raw(c)),
    ]);
    final newTrak = _box('trak', [
      timed(tkhd, inMovie, 20, 28),
      ?edits,
      for (final c in inside(trak))
        if (c.type != 'tkhd' && c.type != 'edts') c.type == 'mdia' ? newMdia : raw(c),
    ]);
    return _box('moov', [
      for (final c in inside(moov))
        if (c.type != 'mvex') c.type == 'mvhd' ? timed(c, inMovie, 16, 24) : (c.type == 'trak' ? newTrak : raw(c)),
    ]);
  }

  final ftyp = _box('ftyp', ['M4A '.codeUnits, _words([0]), 'M4A mp42isom'.codeUnits]);
  final audio = chunkData.fold(0, (n, c) => n + c.length);
  // The header's size doesn't depend on the positions written into it.
  var at = ftyp.length + header(List.filled(chunkData.length, 0)).length + 8;
  if (at + audio > 0xffffffff) return null;
  final offsets = <int>[];
  for (final chunk in chunkData) {
    offsets.add(at);
    at += chunk.length;
  }
  final out = BytesBuilder(copy: false)
    ..add(ftyp)
    ..add(header(offsets))
    ..add(_words([audio + 8]))
    ..add('mdat'.codeUnits);
  for (final chunk in chunkData) {
    out.add(chunk);
  }
  return out.takeBytes();
}
