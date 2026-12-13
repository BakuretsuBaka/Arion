import 'dart:io';

import 'package:arion/services/open_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('arion_drop'));
  tearDown(() => dir.delete(recursive: true));

  String file(String name) => (File(p.join(dir.path, name))..createSync(recursive: true)).path;

  test('files and folders give their music, in name order', () async {
    final single = file('single.FLAC');
    final b = file('album/b.mp3'), a = file('album/a.m4a'), deep = file('album/cd2/c.ogg');
    file('album/cover.jpg');
    file('album/._a.m4a');
    file('album/.hidden/x.mp3');
    final notes = file('notes.txt');
    expect(await droppedAudioFiles([single, p.join(dir.path, 'album'), notes]), [single, a, b, deep]);
    expect(await droppedAudioFiles([notes]), isEmpty);
    expect((await droppedAudioFiles([p.join(dir.path, 'album')], limit: 2)).length, 2);
  });
}
