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

/// Two pieces of two "samples" each, no length in the header: what a saved
/// stream looks like.
Uint8List fragmented() {
  final head = [
    ...box('ftyp', 'iso5'.codeUnits),
    ...box('moov', [
      ...box('mvhd', words([0, 0, 0, 1000, 0])),
      ...box('trak', [
        ...box('tkhd', words([0, 0, 0, 1, 0, 0])),
        ...box('mdia', [
          ...box('mdhd', words([0, 0, 0, 1000, 0])),
          ...box('minf', box('stbl', [...box('stsd', words([0, 0])), ...box('stsz', words([0, 0, 0]))])),
        ]),
      ]),
      ...box('mvex', box('trex', words([0, 1, 1, 500, 0, 0]))),
      ...box('udta', 'my tags'.codeUnits),
    ]),
  ];
  List<int> piece(String audio) {
    // Flags: data offset and sample sizes; offsets count from the moof.
    List<int> moof(int offset) => box('moof', box('traf', [
      ...box('tfhd', words([0x020000, 1])),
      ...box('trun', words([0x201, 2, offset, 3, 3])),
    ]));
    return [...moof(moof(0).length + 8), ...box('mdat', audio.codeUnits)];
  }

  return Uint8List.fromList([...head, ...piece('abcdef'), ...piece('ghijkl')]);
}

void main() {
  test('a fragmented file becomes an ordinary one, audio and tags intact', () async {
    final dir = await Directory.systemTemp.createTemp('arion_mp4');
    addTearDown(() => dir.delete(recursive: true));
    final file = File(p.join(dir.path, 'a.m4a'))..writeAsBytesSync(fragmented());
    final copy = p.join(dir.path, 'copy.m4a');

    expect(await defragmentMp4(file.path, to: copy), isTrue);
    expect(file.readAsBytesSync(), fragmented(), reason: 'the original is left alone');

    expect(await defragmentMp4(file.path), isTrue);
    expect(file.readAsBytesSync(), File(copy).readAsBytesSync());
    final text = String.fromCharCodes(file.readAsBytesSync());
    expect(text, contains('abcdefghijkl'));
    expect(text, contains('my tags'));
    expect(text, isNot(contains('moof')));
    expect(text, isNot(contains('mvex')));
    // Four samples of 500 at 1000 a second.
    final at = text.indexOf('mvhd') + 4 + 16;
    expect(ByteData.sublistView(file.readAsBytesSync()).getUint32(at), 2000);
    expect(await defragmentMp4(file.path), isFalse);
  });

  test('anything else is left alone', () async {
    final dir = await Directory.systemTemp.createTemp('arion_mp4');
    addTearDown(() => dir.delete(recursive: true));
    for (final (name, bytes) in [('cut.m4a', fragmented().sublist(0, 300)), ('noise.m4a', Uint8List.fromList(List.filled(64, 7))), ('a.mp3', fragmented())]) {
      final file = File(p.join(dir.path, name))..writeAsBytesSync(bytes);
      expect(await defragmentMp4(file.path), isFalse, reason: name);
      expect(file.readAsBytesSync(), bytes, reason: name);
    }
  });
}
