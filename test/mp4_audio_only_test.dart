import 'dart:io';
import 'dart:typed_data';

import 'package:arion/services/mp4_defragment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

List<int> words(List<int> values) {
  final data = ByteData(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    data.setUint32(i * 4, values[i]);
  }
  return data.buffer.asUint8List();
}

List<int> box(String type, [List<int> body = const []]) => [...words([body.length + 8]), ...type.codeUnits, ...body];

List<int> track(String kind, List<int> sampleSizes, int perChunk, int offsetA, int offsetB, {List<int> tref = const []}) => box('trak', [
  ...box('tkhd', words([0, 0, 0, 1, 0, 0])),
  ...tref,
  ...box('mdia', [
    ...box('mdhd', words([0, 0, 0, 1000, 0])),
    ...box('hdlr', [...words([0, 0]), ...kind.codeUnits, ...List.filled(12, 0)]),
    ...box('minf', box('stbl', [
      ...box('stsd', words([0, 0])),
      ...box('stsz', words([0, 0, sampleSizes.length, ...sampleSizes])),
      ...box('stsc', words([0, 1, 1, perChunk, 1])),
      ...box('stco', words([0, 2, offsetA, offsetB])),
    ])),
  ]),
]);

/// A "video" with pictures of 4 bytes and sound of 3, four pieces in turn:
/// picture, sound, picture, sound. [other] adds a track of another kind.
Uint8List video({bool moovFirst = true, String? other, bool withVideo = true, bool chapters = false}) {
  const v1 = 'VVVV', a1 = 'AAABBB', v2 = 'WWWW', a2 = 'CCCDDD';
  List<int> moov(int base) {
    final v1At = base, a1At = v1At + 4, v2At = a1At + 6, a2At = v2At + 4;
    return box('moov', [
      ...box('mvhd', words([0, 0, 0, 1000, 0])),
      if (withVideo) ...track('vide', [4, 4], 1, v1At, v2At, tref: chapters ? box('tref', box('chap', words([3]))) : const []),
      ...track('soun', [3, 3, 3, 3], 2, a1At, a2At),
      if (other != null) ...track(other, [1], 1, v1At, v1At),
      ...box('udta', 'my tags'.codeUnits),
    ]);
  }

  final ftyp = box('ftyp', 'isom'.codeUnits);
  final mdat = box('mdat', [...v1.codeUnits, ...a1.codeUnits, ...v2.codeUnits, ...a2.codeUnits]);
  if (moovFirst) {
    final size = moov(0).length;
    return Uint8List.fromList([...ftyp, ...moov(ftyp.length + size + 8), ...mdat]);
  }
  return Uint8List.fromList([...ftyp, ...mdat, ...moov(ftyp.length + 8)]);
}

int at(List<int> bytes, String text) {
  final found = String.fromCharCodes(bytes).indexOf(text);
  expect(found, isNonNegative, reason: text);
  return found;
}

bool has(List<int> bytes, String text) => String.fromCharCodes(bytes).contains(text);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('arion_audio_only'));
  tearDown(() => dir.deleteSync(recursive: true));

  File save(Uint8List bytes, [String name = 'clip.mp4']) => File(p.join(dir.path, name))..writeAsBytesSync(bytes);

  for (final moovFirst in [true, false]) {
    test('keeps the sound and nothing else (header ${moovFirst ? 'first' : 'last'})', () async {
      final file = save(video(moovFirst: moovFirst));
      expect(await dropMp4Video(file.path), isTrue);
      final out = file.readAsBytesSync();
      expect(has(out, 'vide'), isFalse);
      expect(has(out, 'soun'), isTrue);
      expect(has(out, 'my tags'), isTrue);
      expect('trak'.allMatches(String.fromCharCodes(out)).length, 1);
      expect(has(out, 'VVVV') || has(out, 'WWWW'), isFalse);
      // The offsets lead to the sound.
      final stco = at(out, 'stco') + 4;
      final data = ByteData.sublistView(out);
      expect(data.getUint32(stco + 4), 2);
      final first = data.getUint32(stco + 8), second = data.getUint32(stco + 12);
      expect(String.fromCharCodes(out, first, first + 6), 'AAABBB');
      expect(String.fromCharCodes(out, second, second + 6), 'CCCDDD');
      // The audio box ends the file, and its size says so.
      final mdat = at(out, 'mdat') - 4;
      expect(data.getUint32(mdat), out.length - mdat);
      expect(File('${file.path}.part').existsSync(), isFalse);
    });
  }

  test('a file without picture is left as it is', () async {
    final bytes = video(withVideo: false);
    final file = save(bytes);
    expect(await dropMp4Video(file.path), isFalse);
    expect(file.readAsBytesSync(), bytes);
  });

  test('subtitles, chapters and other tracks go with the picture', () async {
    for (final bytes in [video(other: 'sbtl'), video(other: 'text', chapters: true), video(other: 'tmcd')]) {
      final file = save(bytes);
      expect(await dropMp4Video(file.path), isTrue);
      final out = file.readAsBytesSync();
      final text = String.fromCharCodes(out);
      expect('trak'.allMatches(text).length, 1);
      expect(text.contains('chap') || text.contains('tref'), isFalse);
      expect(text.contains('soun'), isTrue);
      expect(text.contains('AAABBB'), isTrue);
    }
  });

  test('a file with two sound tracks is left as it is', () async {
    final bytes = video(other: 'soun');
    final file = save(bytes);
    expect(await dropMp4Video(file.path), isFalse);
    expect(file.readAsBytesSync(), bytes);
  });

  test('a cut-short file and other file types are left as they are', () async {
    final bytes = video();
    final cut = save(Uint8List.sublistView(bytes, 0, bytes.length - 5));
    expect(await dropMp4Video(cut.path), isFalse);
    expect(cut.lengthSync(), bytes.length - 5);
    final other = save(bytes, 'song.mp3');
    expect(await dropMp4Video(other.path), isFalse);
    expect(other.readAsBytesSync(), bytes);
  });

  group('streamed', () {
    /// Picture track 1 and sound track 2, each piece with one picture of 4
    /// bytes and two sounds of 3. [positions] false leaves out the offsets.
    Uint8List streamed({bool positions = true, bool withVideo = true}) {
      List<int> track(int id, String kind) => box('trak', [
        ...box('tkhd', words([0, 0, 0, id, 0, 0])),
        ...box('mdia', [
          ...box('mdhd', words([0, 0, 0, 1000, 0])),
          ...box('hdlr', [...words([0, 0]), ...kind.codeUnits, ...List.filled(12, 0)]),
          ...box('minf', box('stbl', [...box('stsd', words([0, 0])), ...box('stsz', words([0, 0, 0]))])),
        ]),
      ]);
      final head = [
        ...box('ftyp', 'iso5'.codeUnits),
        ...box('moov', [
          ...box('mvhd', words([0, 0, 0, 1000, 0])),
          if (withVideo) ...track(1, 'vide'),
          ...track(2, 'soun'),
          ...box('mvex', [...box('trex', words([0, 1, 1, 40, 0, 0])), ...box('trex', words([0, 2, 1, 500, 0, 0]))]),
          ...box('udta', 'my tags'.codeUnits),
        ]),
      ];
      List<int> moof(int video, int sound) => box('moof', [
        if (withVideo)
          ...box('traf', [
            ...box('tfhd', words([0x020000, 1])),
            ...box('trun', words(positions ? [0x201, 1, video, 4] : [0x200, 1, 4])),
          ]),
        ...box('traf', [
          ...box('tfhd', words([0x020000, 2])),
          ...box('trun', words(positions ? [0x201, 2, sound, 3, 3] : [0x200, 2, 3, 3])),
        ]),
      ]);
      List<int> piece(String picture, String audio) {
        final size = moof(0, 0).length;
        return [
          ...moof(size + 8, size + 8 + (withVideo ? 4 : 0)),
          ...box('mdat', [if (withVideo) ...picture.codeUnits, ...audio.codeUnits]),
        ];
      }

      return Uint8List.fromList([...head, ...piece('VVVV', 'AAABBB'), ...piece('WWWW', 'CCCDDD')]);
    }

    test('keeps the sound of a streamed video, in one ordinary file', () async {
      final file = save(streamed());
      expect(await dropMp4Video(file.path), isTrue);
      final out = file.readAsBytesSync();
      final text = String.fromCharCodes(out);
      expect(text.contains('moof'), isFalse);
      expect(text.contains('vide'), isFalse);
      expect(text.contains('VVVV') || text.contains('WWWW'), isFalse);
      expect(text.contains('AAABBBCCCDDD'), isTrue);
      expect(text.contains('my tags'), isTrue);
      expect('trak'.allMatches(text).length, 1);
      // Four sounds of 500 each: the sound's own default, not the picture's.
      final mdhd = at(out, 'mdhd') + 4;
      expect(ByteData.sublistView(out).getUint32(mdhd + 16), 2000);
    });

    test('a streamed file without positions in it is left as it is', () async {
      final bytes = streamed(positions: false);
      final file = save(bytes);
      expect(await dropMp4Video(file.path), isFalse);
      expect(file.readAsBytesSync(), bytes);
    });

    test('a streamed file without picture is not touched here', () async {
      final bytes = streamed(withVideo: false);
      final file = save(bytes);
      expect(await dropMp4Video(file.path), isFalse);
      expect(file.readAsBytesSync(), bytes);
    });
  });
}
