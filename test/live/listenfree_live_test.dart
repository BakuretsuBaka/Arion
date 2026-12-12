// Real searches against the servers behind listenfree.in.
// Run with: flutter test test/live/listenfree_live_test.dart --run-skipped
@Tags(['live'])
library;

import 'package:arion/sources/listenfree.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ListenFree songs, album, artist, playlist and stream', () async {
    final source = ListenFreeSource();
    final songs = await source.search('closer chainsmokers');
    expect(songs, isNotEmpty);
    final t = songs.first.track!;
    expect(t.duration, isNotNull);
    final res = await httpClient.get(Uri.parse(t.uri!), headers: {'User-Agent': userAgent, 'Range': 'bytes=0-1023'});
    expect(res.statusCode, anyOf(200, 206));
    final albums = await source.searchAlbums('collage ep');
    expect((await source.expand(albums.first)), isNotEmpty);
    final artists = await source.searchArtists('the weeknd');
    final page = await source.artist(artists.first);
    expect(page.topSongs, isNotEmpty);
    final lists = await source.searchPlaylists('hits');
    expect((await source.expand(lists.first)), isNotEmpty);
  });
}
