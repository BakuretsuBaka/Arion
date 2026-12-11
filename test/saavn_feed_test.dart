import 'dart:convert';
import 'dart:io';

import 'package:arion/sources/saavn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a feed song without an artist gets it from its own page', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    const enc = 'ID2ieOjCrwfgWvL5sXl4B1ImC5QfbsDy3oAkJDMbq8VkXOZU65DcFdrDhsTWIRT7u/8vMld9DHecVMFCBmD5/Rw7tS9a8Gtq';
    Map<String, dynamic> song(Map artists, String subtitle) => {
      'id': 'x1', 'token': 'T1', 'type': 'song', 'title': 'Same Name', 'subtitle': subtitle,
      'more_info': {'encrypted_media_url': enc, 'artists': artists, 'album': 'Same Name'},
    };
    server.listen((req) {
      final body = req.uri.path.endsWith('/home')
          ? {'modules': [{'title': 'New Releases', 'items': [for (var i = 0; i < 3; i++) song({'primary': []}, 'Same Name')]}]}
          : song({'primary': [{'name': 'Imagine Dragons'}, {'name': 'LiL Baby'}]}, 'Imagine Dragons - Same Name');
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body))
        ..close();
    });
    final shelves = await SaavnSource(host: 'http://127.0.0.1:${server.port}').discover();
    expect(shelves.single.items.first.track!.artist, 'Imagine Dragons, LiL Baby');
    expect(shelves.single.items.first.subtitle, 'Imagine Dragons, LiL Baby');
  });
}
