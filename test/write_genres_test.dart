import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:arion/services/write_genres.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List _box(String type, List<int> payload) {
  final out = Uint8List(8 + payload.length);
  ByteData.sublistView(out).setUint32(0, out.length);
  out.setAll(4, type.codeUnits);
  out.setAll(8, payload);
  return out;
}

List<int> _u32(int v) => (ByteData(4)..setUint32(0, v)).buffer.asUint8List();

Uint8List _bareM4a() {
  final ftyp = _box('ftyp', 'M4A \x00\x00\x00\x00isom'.codeUnits);
  List<int> moov(int audioAt) => _box('moov', [
    ..._box('mvhd', [...List.filled(12, 0), ..._u32(1000), ..._u32(1000), ...List.filled(80, 0)]),
    ..._box('trak', _box('mdia', _box('minf', _box('stbl', _box('stco', [..._u32(0), ..._u32(1), ..._u32(audioAt)]))))),
  ]);
  final audioAt = ftyp.length + moov(0).length + 8;
  return Uint8List.fromList([...ftyp, ...moov(audioAt), ..._box('mdat', 'AUDIO'.codeUnits)]);
}

void main() {
  test('found genres are written only into files that have none', () async {
    final dir = Directory.systemTemp.createTempSync('arion-write-genres');
    addTearDown(() => dir.deleteSync(recursive: true));
    Track song(String name, {List<String> genres = const [], bool exists = true, String ext = 'm4a'}) {
      final path = p.join(dir.path, '$name.$ext');
      if (exists) File(path).writeAsBytesSync(_bareM4a());
      return Track(id: 'local:$path', title: name, artist: 'Band', origin: TrackOrigin.local, path: path, genres: genres);
    }

    final plain = song('plain'), unknown = song('unknown'), has = song('has', genres: const ['Jazz']);
    final gone = song('gone', exists: false), online = Track(id: 'yt:a', title: 'Online', artist: 'Band', origin: TrackOrigin.youtube);
    final wanted = songsNeedingGenres([plain, unknown, has, gone, online, song('odd', ext: 'ogg')]);
    expect(wanted.map((t) => t.title), ['plain', 'unknown']);

    final progress = <int>[];
    final result = await writeFoundGenres(
      wanted,
      genresFor: (t) async => t.title == 'plain' ? const ['Pop', 'Rock'] : const [],
      onProgress: progress.add,
    );
    expect((result.written, result.none, result.failed), (1, 1, 0));
    expect(progress, [1, 2]);
    expect(TrackMetadata.genresIn(File(plain.path!)), ['Pop', 'Rock']);
    expect(TrackMetadata.genresIn(File(unknown.path!)), isEmpty);

    // Stopped part-way, nothing more is touched.
    final other = song('other');
    var stop = false;
    final stopped = await writeFoundGenres([other, song('last')], genresFor: (t) async => const ['Pop'], onProgress: (_) => stop = true, cancelled: () => stop);
    expect(stopped.written, 1);
    expect(TrackMetadata.genresIn(File(p.join(dir.path, 'last.m4a'))), isEmpty);
  });
}
