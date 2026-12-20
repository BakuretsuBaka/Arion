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

bool _rewrite(String path, String? to, {bool dropPicture = false}) {
  final file = File(path);
  final out = remux(file.readAsBytesSync(), dropPicture: dropPicture);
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
///
/// With [dropPicture] the file may also have picture (and subtitle) tracks
/// besides one sound track: only the sound is written.
Uint8List? remux(Uint8List bytes, {bool dropPicture = false}) {
  final data = ByteData.sublistView(bytes);
  final top = _boxes(bytes, 0, bytes.length);
  final moov = top.where((b) => b.type == 'moov').firstOrNull;
  if (moov == null || !top.any((b) => b.type == 'moof')) return null;

  List<_Box> inside(_Box b) => _boxes(bytes, b.body, b.end);
  _Box? child(_Box? b, String type) => b == null ? null : inside(b).where((c) => c.type == type).firstOrNull;
  Uint8List raw(_Box b) => Uint8List.sublistView(bytes, b.start, b.end);

  final traks = inside(moov).where((b) => b.type == 'trak').toList();
  final _Box trak;
  if (dropPicture) {
    final sound = _soundOnly(bytes, traks);
    if (sound == null) return null;
    trak = sound;
  } else {
    if (traks.length != 1) return null;
    trak = traks.single;
  }
  final mdia = child(trak, 'mdia'), minf = child(mdia, 'minf'), stbl = child(minf, 'stbl');
  final tkhd = child(trak, 'tkhd'), mdhd = child(mdia, 'mdhd'), mvhd = child(moov, 'mvhd'), stsd = child(stbl, 'stsd');
  if (tkhd == null || mdhd == null || mvhd == null || stsd == null || minf == null) return null;
  // Songs already listed in the header would be lost.
  final listed = child(stbl, 'stsz');
  if (listed != null && data.getUint32(listed.body + 8) != 0) return null;

  final id = data.getUint32(tkhd.body + (bytes[tkhd.body] == 0 ? 12 : 20));
  var defaultDuration = 0, defaultSize = 0;
  final mvex = child(moov, 'mvex');
  for (final trex in mvex == null ? <_Box>[] : inside(mvex).where((b) => b.type == 'trex')) {
    if (dropPicture && data.getUint32(trex.body + 4) != id) continue;
    defaultDuration = data.getUint32(trex.body + 12);
    defaultSize = data.getUint32(trex.body + 16);
    break;
  }

  final sizes = <int>[], durations = <int>[], chunkCounts = <int>[], chunkData = <Uint8List>[];
  for (final moof in top.where((b) => b.type == 'moof')) {
    var next = moof.start;
    for (final traf in inside(moof).where((b) => b.type == 'traf')) {
      final tfhd = child(traf, 'tfhd');
      if (tfhd == null) return null;
      // Another track's piece: not ours to keep.
      if (dropPicture && data.getUint32(tfhd.body + 4) != id) continue;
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
        // Without a position, where it starts depends on the other tracks.
        if (dropPicture && f & 0x1 == 0) return null;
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
        // A link to a track that is gone (chapters) goes too.
        if (c.type != 'tkhd' && c.type != 'edts' && !(dropPicture && c.type == 'tref')) c.type == 'mdia' ? newMdia : raw(c),
    ]);
    return _box('moov', [
      for (final c in inside(moov))
        if (c.type != 'mvex' && (c.type != 'trak' || c.start == trak.start))
          c.type == 'mvhd' ? timed(c, inMovie, 16, 24) : (c.type == 'trak' ? newTrak : raw(c)),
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

/// What a saved audio file needs before it is kept or handed on: a video
/// reduced to its sound (and called .m4a then), a streamed file made ordinary.
/// Returns the file's path, which changes when it was renamed.
Future<String> finishAudioFile(String path) async {
  if (await dropMp4Video(path)) {
    final renamed = '${path.substring(0, path.lastIndexOf('.'))}.m4a';
    await File(path).rename(renamed);
    return renamed;
  }
  await defragmentMp4(path);
  return path;
}

/// A video saved from a link has picture and sound in one file. This rewrites
/// an ordinary MP4 as its sound alone: the audio is copied as it is, and so
/// are the tags and cover. Returns true if it did.
///
/// Everything but the sound goes: picture, subtitles, chapters. Anything
/// unusual is left alone, and it never throws: files with two sound tracks,
/// damaged ones and files over 4 GB. The picture then stays.
Future<bool> dropMp4Video(String path) async {
  if (!RegExp(r'\.(mp4|m4v)$', caseSensitive: false).hasMatch(path)) return false;
  try {
    return await Isolate.run(() => _keepSound(path));
  } catch (_) {
    return false; // cut short, damaged or not readable
  }
}

bool _keepSound(String path) {
  final file = File(path);
  final input = file.openSync();
  final part = File('$path.part');
  try {
    final length = input.lengthSync();
    final top = <_Box>[];
    for (var at = 0; at + 8 <= length;) {
      input.setPositionSync(at);
      final head = input.readSync(16);
      final data = ByteData.sublistView(head);
      var size = data.getUint32(0), header = 8;
      if (size == 1) {
        if (head.length < 16) return false;
        size = data.getUint64(8);
        header = 16;
      } else if (size == 0) {
        size = length - at;
      }
      if (size < header || at + size > length) return false;
      top.add(_Box(String.fromCharCodes(head, 4, 8), at, at + header, at + size));
      at += size;
    }
    final moovs = top.where((b) => b.type == 'moov').toList();
    if (moovs.length != 1) return false;
    if (top.any((b) => b.type == 'moof')) {
      // Streamed: the pieces are read whole, so only files of a sensible size.
      input.closeSync();
      return length <= 256 * 1024 * 1024 && _rewrite(path, null, dropPicture: true);
    }
    if (moovs.single.end - moovs.single.start > 64 * 1024 * 1024) return false;

    Uint8List read(_Box b) {
      input.setPositionSync(b.start);
      final bytes = input.readSync(b.end - b.start);
      if (bytes.length != b.end - b.start) throw RangeError('box');
      return bytes;
    }

    // Boxes before the audio that are neither headers nor padding stay.
    final lead = [
      for (final b in top)
        if (!const {'moov', 'mdat', 'free', 'skip', 'wide'}.contains(b.type)) b,
    ];
    if (lead.fold(0, (n, b) => n + b.end - b.start) > 32 * 1024 * 1024) return false;
    final leadBytes = BytesBuilder(copy: false);
    for (final b in lead) {
      leadBytes.add(read(b));
    }

    final m = read(moovs.single);
    final d = ByteData.sublistView(m);
    final root = _boxes(m, 0, m.length).single;
    List<_Box> inside(_Box b) => _boxes(m, b.body, b.end);
    _Box? child(_Box? b, String type) => b == null ? null : inside(b).where((c) => c.type == type).firstOrNull;
    Uint8List raw(_Box b) => Uint8List.sublistView(m, b.start, b.end);
    final sound = _soundOnly(m, inside(root).where((b) => b.type == 'trak').toList());
    if (sound == null) return false;
    final mdia = child(sound, 'mdia')!;
    final minf = child(mdia, 'minf'), stbl = child(minf, 'stbl');
    final stsz = child(stbl, 'stsz'), stsc = child(stbl, 'stsc');
    final stco = child(stbl, 'stco'), co64 = child(stbl, 'co64');
    if (minf == null || stbl == null || stsz == null || stsc == null) return false;
    if ((stco == null) == (co64 == null)) return false;
    final table = (stco ?? co64)!, wide = stco == null;

    final fixed = d.getUint32(stsz.body + 4), count = d.getUint32(stsz.body + 8);
    if (fixed == 0 && stsz.body + 12 + count * 4 > stsz.end) return false;
    int sampleSize(int i) => fixed != 0 ? fixed : d.getUint32(stsz.body + 12 + i * 4);
    final runs = d.getUint32(stsc.body + 4);
    if (runs == 0 || stsc.body + 8 + runs * 12 > stsc.end) return false;
    int first(int run) => d.getUint32(stsc.body + 8 + run * 12);
    int perChunk(int run) => d.getUint32(stsc.body + 12 + run * 12);
    final chunks = d.getUint32(table.body + 4);
    if (chunks == 0 || table.body + 8 + chunks * (wide ? 8 : 4) > table.end) return false;
    int offsetOf(int i) => wide ? d.getUint64(table.body + 8 + i * 8) : d.getUint32(table.body + 8 + i * 4);

    final sizes = <int>[];
    var sample = 0, run = 0;
    for (var c = 0; c < chunks; c++) {
      while (run + 1 < runs && first(run + 1) <= c + 1) {
        run++;
      }
      final per = perChunk(run);
      if (sample + per > count) return false;
      var n = 0;
      for (var k = 0; k < per; k++) {
        n += sampleSize(sample + k);
      }
      sample += per;
      sizes.add(n);
      if (offsetOf(c) + n > length) return false;
    }
    if (sample != count) return false;
    final audio = sizes.fold(0, (a, b) => a + b);
    if (audio + 8 > 0xffffffff) return false;

    Uint8List swapIn(_Box parent, _Box old, Uint8List replacement) =>
        _box(parent.type, [for (final c in inside(parent)) c.start == old.start ? replacement : raw(c)]);
    Uint8List header(List<int> offsets) {
      final newStbl = swapIn(stbl, table, _box('stco', [_words([0, offsets.length, ...offsets])]));
      final swapped = swapIn(sound, mdia, swapIn(mdia, minf, swapIn(minf, stbl, newStbl)));
      // A link to a track that is gone (chapters) goes too.
      final newTrak = _box('trak', [
        for (final c in _boxes(swapped, 8, swapped.length))
          if (c.type != 'tref') Uint8List.sublistView(swapped, c.start, c.end),
      ]);
      return _box('moov', [
        for (final c in inside(root))
          if (c.type != 'trak')
            raw(c)
          else if (c.start == sound.start)
            newTrak,
      ]);
    }

    // The header's size doesn't depend on the positions written into it.
    var at = leadBytes.length + header(List.filled(chunks, 0)).length + 8;
    final offsets = <int>[];
    for (final size in sizes) {
      offsets.add(at);
      at += size;
    }
    final out = part.openSync(mode: FileMode.write);
    try {
      out
        ..writeFromSync(leadBytes.takeBytes())
        ..writeFromSync(header(offsets))
        ..writeFromSync(_words([audio + 8]))
        ..writeFromSync('mdat'.codeUnits);
      for (var c = 0; c < chunks; c++) {
        input.setPositionSync(offsetOf(c));
        for (var left = sizes[c]; left > 0;) {
          final piece = input.readSync(left < 1 << 20 ? left : 1 << 20);
          if (piece.isEmpty) throw RangeError('samples');
          out.writeFromSync(piece);
          left -= piece.length;
        }
      }
      out.flushSync();
    } finally {
      out.closeSync();
    }
    input.closeSync();
    final modified = file.lastModifiedSync();
    part.renameSync(path);
    File(path).setLastModifiedSync(modified);
    return true;
  } catch (_) {
    if (part.existsSync()) part.deleteSync();
    rethrow;
  } finally {
    try {
      input.closeSync();
    } catch (_) {}
  }
}

String _kind(Uint8List b, _Box trak) {
  final mdia = _boxes(b, trak.body, trak.end).where((c) => c.type == 'mdia').firstOrNull;
  if (mdia == null) return '';
  final hdlr = _boxes(b, mdia.body, mdia.end).where((c) => c.type == 'hdlr').firstOrNull;
  if (hdlr == null || hdlr.end < hdlr.body + 12) return '';
  return String.fromCharCodes(b, hdlr.body + 8, hdlr.body + 12);
}

/// The one sound track of [traks], when there is something else to drop:
/// picture, subtitles, chapters. Null if there are two sound tracks (which is
/// the song?) or nothing but sound.
_Box? _soundOnly(Uint8List b, List<_Box> traks) {
  final kinds = [for (final t in traks) _kind(b, t)];
  if (traks.length < 2 || kinds.where((k) => k == 'soun').length != 1 || !kinds.contains('vide')) return null;
  return traks[kinds.indexOf('soun')];
}
