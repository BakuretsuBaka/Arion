// Asks each server for a song outside India's own catalog. Not saavn.sumit.co,
// which has JioSaavn's smaller catalog.
// Run with: flutter test test/live/saavn_servers_live_test.dart --run-skipped
@Tags(['live'])
library;

import 'package:arion/sources/listenfree.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final host in ListenFreeSource.defaultHosts.where((h) => !h.contains('saavn.sumit.co'))) {
    test('$host has the full catalog', () async {
      final source = ListenFreeSource(hosts: [host]);
      final t = (await source.search('rammstein sonne')).first.track!;
      expect((t.artist, t.title), ('Rammstein', 'Sonne'));
      final res = await httpClient.get(Uri.parse(t.uri!), headers: {'User-Agent': userAgent, 'Range': 'bytes=0-1023'});
      expect(res.statusCode, anyOf(200, 206));
      final album = (await source.searchAlbums('evolve imagine dragons')).first;
      expect(await source.expand(album), isNotEmpty);
      final artist = (await source.searchArtists('the weeknd')).first;
      expect((await source.artist(artist)).topSongs, isNotEmpty);
      final playlist = (await source.searchPlaylists('hits')).first;
      expect(await source.expand(playlist), isNotEmpty);
    });
  }
}
