import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/lrc_files.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Uint8List _box(String type, List<int> payload) {
  final size = ByteData(4)..setUint32(0, payload.length + 8);
  return Uint8List.fromList([...size.buffer.asUint8List(), ...type.codeUnits, ...payload]);
}

final _frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
final _audio = [for (var i = 0; i < 20; i++) ..._frame];

/// A FLAC with only its stream description, then some audio.
List<int> _flac() => [
  ...'fLaC'.codeUnits,
  0x80, 0, 0, 34,
  0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0,
  0x0a, 0xc4, 0x42, 0xf0, 0, 0, 0, 0,
  ...List.filled(16, 0),
  1, 2, 3, 4,
];

List<int> _m4a() => [
  ..._box('ftyp', 'M4A \x00\x00\x00\x00isom'.codeUnits),
  ..._box('moov', _box('mvhd', [...List.filled(12, 0), 0, 0, 3, 232, 0, 0, 39, 16, ...List.filled(80, 0)])),
  ..._box('mdat', [1, 2, 3, 4]),
];

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('arion_lyrics_files'));
  tearDown(() => dir.delete(recursive: true));
  const words = '[00:01.00]Erste Zeile\n[00:02.50]Zweite, ünd ☺';

  for (final (name, bytes) in [('mp3', _audio), ('flac', _flac()), ('m4a', _m4a())]) {
    test('lyrics go into an $name, survive later tag edits and are not replaced', () async {
      final file = File(p.join(dir.path, 'a.$name'))..writeAsBytesSync(bytes);
      expect(await TrackMetadata.addLyrics(file.path, words), isTrue);
      expect(TrackMetadata.lyricsIn(file), words);
      expect(await TrackMetadata.addLyrics(file.path, 'other'), isFalse);

      await TrackMetadata.write(file.path, title: 'Title', artist: 'Artist', album: 'Album');
      expect(readMetadata(file).title, 'Title');
      expect(TrackMetadata.lyricsIn(file), words);
      final tail = name == 'mp3' ? _audio : [1, 2, 3, 4];
      final now = file.readAsBytesSync();
      expect(now.sublist(now.length - tail.length), tail);

      // Into a file that already has other tags.
      final tagged = File(p.join(dir.path, 'b.$name'))..writeAsBytesSync(bytes);
      await TrackMetadata.write(tagged.path, title: 'Kept', artist: 'Artist', album: 'Album');
      expect(await TrackMetadata.addLyrics(tagged.path, words), isTrue);
      expect((readMetadata(tagged).title, TrackMetadata.lyricsIn(tagged)), ('Kept', words));
    });
  }

  test('only Arion’s own .lrc moves and goes with its song', () async {
    final song = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([1]);
    final lrc = File(p.join(dir.path, 'a.lrc'));
    await writeLrc(song.path, const [LyricLine(Duration(seconds: 62, milliseconds: 340), 'la')]);
    expect(lrc.readAsStringSync(), '[re:Arion]\n[01:02.34]la\n');
    expect(Lyrics.parseLrc(lrc.readAsStringSync()).single.text, 'la');

    final moved = p.join(dir.path, 'b.mp3');
    moveLrc(song.path, moved);
    expect((lrc.existsSync(), File(p.join(dir.path, 'b.lrc')).existsSync()), (false, true));
    await deleteLrc(moved);
    expect(File(p.join(dir.path, 'b.lrc')).existsSync(), isFalse);

    lrc.writeAsStringSync('[00:01.00]mine');
    await writeLrc(song.path, const [LyricLine(Duration.zero, 'x')]);
    await deleteLrc(song.path);
    expect(lrc.readAsStringSync(), '[00:01.00]mine');
  });

  test('plain words in a download give way to timed ones, but not in your own files', () async {
    final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync(_audio);
    await TrackMetadata.addLyrics(file.path, 'plain words');
    final service = LyricsService(
      client: MockClient((_) async => http.Response('{"syncedLyrics":"[00:01.00]timed words","duration":10}', 200)),
      dir: () async => dir,
      fileFor: (_) => file.path,
    );
    Track song(TrackOrigin origin) => Track(id: '${origin.name}:a', title: 'A', artist: 'Band', origin: origin, duration: const Duration(seconds: 10));
    expect((await service.get(song(TrackOrigin.saavn)))?.synced?.single.text, 'timed words');
    final own = LyricsService(client: MockClient((_) async => http.Response('', 404)), dir: () async => dir, fileFor: (_) => file.path);
    expect((await own.get(song(TrackOrigin.local)))?.plain, 'plain words');
    final none = LyricsService(client: MockClient((_) async => http.Response('[]', 404)), dir: () async => dir, fileFor: (_) => file.path);
    expect((await none.get(Track(id: 'saavn:b', title: 'B', artist: 'Band', origin: TrackOrigin.saavn)))?.plain, 'plain words');
  });

  test('two songs sharing a name get no .lrc of their own, and keep one already there', () async {
    final mp3 = File(p.join(dir.path, 'same.mp3'))..writeAsBytesSync(_audio);
    final lrc = File(p.join(dir.path, 'same.lrc'));
    await writeLrc(mp3.path, const [LyricLine(Duration.zero, 'x')]);
    expect(lrc.existsSync(), isTrue);
    final flac = File(p.join(dir.path, 'same.flac'))..writeAsBytesSync(const [0]);
    mp3.deleteSync();
    await deleteLrc(mp3.path);
    expect(lrc.existsSync(), isTrue);
    lrc.deleteSync();
    mp3.writeAsBytesSync(_audio);
    await writeLrc(flac.path, const [LyricLine(Duration.zero, 'x')]);
    expect(lrc.existsSync(), isFalse);
  });
}
