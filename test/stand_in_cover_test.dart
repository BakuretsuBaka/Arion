import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('a coverless Mail.ru download gets the picture the app shows', () async {
    final dir = Directory.systemTemp.createTempSync('arion_stand_in');
    addTearDown(() => dir.deleteSync(recursive: true));
    final picture = img.encodeJpg(img.Image(width: 8, height: 8));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.headers.contentType = ContentType('image', 'jpeg');
      request.response.add(picture);
      request.response.close();
    });
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    final downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), artwork: ArtworkCache(Directory('${dir.path}/art')))
      ..standInCover = (_) async => 'http://127.0.0.1:${server.port}/artist.jpg';
    addTearDown(downloads.dispose);
    await downloads.tagFile(Track(id: 'mailru:1', title: 'Fukk!', artist: 'Zillakami', origin: TrackOrigin.mailru), file.path);
    expect(readMetadata(file, getImage: true).pictures.single.bytes, picture);
  });
}
