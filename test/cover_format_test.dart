import 'dart:io';

import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('a cover in a format files don’t take is saved as JPEG', () async {
    final folder = await Directory.systemTemp.createTemp('arion-cover-format');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/song.mp3');
    await file.writeAsBytes([for (var i = 0; i < 200; i++) ...[0xFF, 0xFB, 0x90, 0x00, ...List.filled(413, 0)]]);
    final gif = img.encodeGif(img.Image(width: 8, height: 8));
    expect(await TrackMetadata.embedCover(file.path, gif), isTrue);
    expect(readMetadata(file, getImage: true).pictures.single.mimetype, 'image/jpeg');
  });
}
