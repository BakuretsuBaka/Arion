// Real searches against Bandcamp, Audius and Mail.ru.
// Run with: flutter test test/live/optional_sources_live_test.dart --run-skipped
@Tags(['live'])
library;

import 'package:arion/core/track.dart';
import 'package:arion/sources/audius.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/mailru.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _playable(String url) async {
  final res = await httpClient.get(Uri.parse(url), headers: {'User-Agent': userAgent, 'Range': 'bytes=0-1023'});
  expect(res.statusCode, anyOf(200, 206), reason: Uri.parse(url).host);
  expect(res.headers['content-type'], startsWith('audio'));
}

void main() {
  test('Bandcamp search, album and stream', () async {
    final source = BandcampSource();
    final songs = await source.search('king gizzard rattlesnake');
    expect(songs, isNotEmpty);
    await _playable((await source.stream(songs.first.track!)).url);
    final albums = await source.searchAlbums('nonagon infinity');
    final tracks = await source.expand(albums.first);
    expect(tracks.length, greaterThan(3));
    expect(tracks.first.duration, isNotNull);
  });

  test('Audius search, albums, artists and stream', () async {
    final source = AudiusSource();
    final songs = await source.search('lofi');
    await _playable(songs.first.track!.uri!);
    final albums = await source.searchAlbums('lofi');
    expect(albums, isNotEmpty);
    expect(await source.expand(albums.first), isNotEmpty);
    final artists = await source.searchArtists('skrillex');
    final page = await source.artist(artists.first);
    expect(page.topSongs, isNotEmpty);
    expect(await source.searchPlaylists('lofi'), isNotEmpty);
  });

  test('Mail.ru search and stream', () async {
    final songs = await MailRuSource().search('daft punk');
    expect(songs.length, greaterThan(5));
    final Track t = songs.first.track!;
    expect(t.uri, startsWith('https://'));
    await _playable(t.uri!);
  });
}
