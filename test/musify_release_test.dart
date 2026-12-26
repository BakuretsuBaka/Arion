import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/sources/musify.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a song told its album stays the copy that asked', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var asked = 0;
    server.listen((r) async {
      asked++;
      r.response.headers.contentType = ContentType.html;
      r.response.write('<a itemprop="inAlbum" href="/release/crossing-1">Crossing</a>');
      await r.response.close();
    });
    final row = Track(
      id: 'musify:9001',
      title: 'Ferry',
      artist: 'Paper Ferries',
      album: 'Ferry',
      origin: TrackOrigin.musify,
      uri: 'musify:9001',
      pageUrl: 'http://127.0.0.1:${server.port}/track/9001',
    );
    final musify = MusifySource();
    expect((await musify.withRelease(row)).album, 'Crossing');

    // The same song later, from its download.
    final downloaded = row.copyWith(path: '/music/ferry.mp3', uri: '/music/ferry.mp3');
    final full = await musify.withRelease(downloaded);
    expect(full.album, 'Crossing');
    expect(full.albumId, '/release/crossing-1');
    expect(full.path, '/music/ferry.mp3');
    expect(full.uri, '/music/ferry.mp3');
    expect(asked, 1, reason: 'the page is read once');
  });
}
