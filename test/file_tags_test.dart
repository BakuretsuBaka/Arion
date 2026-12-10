import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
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

/// An .m4a without any tag section, its audio after "moov".
Uint8List _bareM4a() {
  final ftyp = _box('ftyp', 'M4A \x00\x00\x00\x00isom'.codeUnits);
  List<int> moov(int audioAt) => _box('moov', [
    ..._box('mvhd', [...List.filled(12, 0), ..._u32(1000), ..._u32(1000), ...List.filled(80, 0)]),
    ..._box('trak', _box('mdia', _box('minf', _box('stbl', _box('stco', [..._u32(0), ..._u32(1), ..._u32(audioAt)]))))),
  ]);
  final audioAt = ftyp.length + moov(0).length + 8;
  return Uint8List.fromList([...ftyp, ...moov(audioAt), ..._box('mdat', 'AUDIO'.codeUnits)]);
}

Track _song({String album = 'Record', String artist = 'Main, Guest', String title = 'Sóng'}) =>
    Track(id: 'yt:a', title: title, artist: artist, album: album, year: 2020, trackNumber: 3, origin: TrackOrigin.youtube);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('arion-tags'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('an m4a with no tag section gets one, and its audio stays findable', () async {
    final file = File(p.join(dir.path, 'a.m4a'))..writeAsBytesSync(_bareM4a());
    expect(await TrackMetadata.tag(file.path, _song()), isTrue);
    final m = readMetadata(file);
    expect((m.title, m.artist, m.album, m.trackNumber), ('Sóng', 'Main, Guest', 'Record', 3));
    // The position stored in "stco" still points at the audio.
    final bytes = file.readAsBytesSync();
    final stco = String.fromCharCodes(bytes).indexOf('stco');
    final at = ByteData.sublistView(bytes).getUint32(stco + 12);
    expect(String.fromCharCodes(bytes.sublist(at, at + 5)), 'AUDIO');
  });

  test('a bare mp3 is tagged; what it already says stays', () async {
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    expect(await TrackMetadata.tag(file.path, _song()), isTrue);
    expect((readMetadata(file).title, readMetadata(file).artist), ('Sóng', 'Main, Guest'));
    expect(await TrackMetadata.tag(file.path, _song(title: 'Other')), isFalse);
    expect(readMetadata(file).title, 'Sóng');
  });

  test('a name cut off at 30 characters is completed', () async {
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    const full = 'Find Yourself (Standerwick Remix)';
    await TrackMetadata.tag(file.path, _song(title: full.substring(0, 30)));
    expect(await TrackMetadata.tag(file.path, _song(title: full)), isTrue);
    expect(readMetadata(file).title, full);
  });

  test('same-named albums stay apart, a compilation stays together', () async {
    var songs = 0;
    Future<String> place(String artist, int coverByte) async {
      final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
      final file = File(p.join(dir.path, 'staged${songs++}.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
      final track = _song(artist: artist, album: 'Hits');
      await TrackMetadata.tag(file.path, track, cover: Uint8List.fromList([0xff, 0xd8, 0xff, coverByte]));
      final folder = await DownloadService.albumFolderFor(dir.path, track, file.path);
      Directory(folder).createSync();
      file.renameSync(p.join(folder, p.basename(file.path)));
      return p.basename(folder);
    }

    expect(await place('Queen', 1), 'Hits');
    expect(await place('ABBA', 2), 'Hits (ABBA)');
    expect(await place('Queen, Guest', 3), 'Hits', reason: 'same artist');
    expect(await place('Someone', 1), 'Hits', reason: 'same cover');
    expect(await place('ABBA', 2), 'Hits (ABBA)');
  });

  test('albums get a folder, singles do not', () {
    expect(DownloadService.albumFolder('m', _song()), p.join('m', 'Record'));
    expect(DownloadService.albumFolder('m', _song(album: 'Aux')), p.join('m', '_Aux'));
    expect(DownloadService.albumFolder('m', _song(album: 'Auxiliary')), p.join('m', 'Auxiliary'));
    // A compilation stays together.
    expect(DownloadService.albumFolder('m', _song(artist: 'Someone else')), p.join('m', 'Record'));
    expect(DownloadService.albumFolder('m', _song(album: 'Unknown album')), 'm');
    expect(DownloadService.albumFolder('m', _song(album: 'Sóng')), 'm');
    expect(DownloadService.albumFolder('m', _song(album: '../x..')), p.join('m', '_.._x'.replaceFirst('_..', '_')));
  });
}
