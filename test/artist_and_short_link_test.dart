import 'dart:convert';

import 'package:arion/services/playlist_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const spotify = 'https://open.spotify.com/intl-de/artist/abc?si=1';
  const deezer = 'https://www.deezer.com/en/artist/27';
  const apple = 'https://music.apple.com/de/artist/daft-punk/5468295';
  const saavn = 'https://www.jiosaavn.com/artist/the-weeknd-songs/FJRb7GbYWrQ_';

  test('artist links are only artist links', () {
    for (final link in [spotify, deezer, apple, saavn]) {
      expect((PlaylistImport.isArtistLink(link), PlaylistImport.isImportLink(link), PlaylistImport.isSongLink(link)), (true, false, false), reason: link);
    }
  });

  test('the artist’s name is read from each', () async {
    final page = jsonEncode({'props': {'pageProps': {'state': {'data': {'entity': {'name': 'Daft Punk'}}}}}});
    expect(await PlaylistImport.artistFromLink(spotify, get: (_) async => '<script id="__NEXT_DATA__" type="application/json">$page</script>'), 'Daft Punk');
    expect(await PlaylistImport.artistFromLink(deezer, get: (_) async => '{"name": "Daft Punk"}'), 'Daft Punk');
    expect(await PlaylistImport.artistFromLink(apple, get: (_) async => '{"results": [{"artistName": "Daft Punk"}]}'), 'Daft Punk');
    expect(await PlaylistImport.artistFromLink(saavn), 'the weeknd');
  });

  test('a short link is followed to Spotify or Deezer only', () async {
    expect(PlaylistImport.isShortLink('https://spotify.link/abc'), isTrue);
    expect(PlaylistImport.isShortLink('https://link.deezer.com/s/abc'), isTrue);
    expect(PlaylistImport.isShortLink('https://spotify.link/'), isFalse);
    const track = 'https://open.spotify.com/track/xyz';
    expect(await PlaylistImport.resolveShort('https://spotify.link/abc', next: (_) async => track), track);
    expect(await PlaylistImport.resolveShort('https://link.deezer.com/s/abc', next: (_) async => 'https://www.deezer.com/deezer-links-404'), isNull);
    var asked = 0;
    expect(await PlaylistImport.resolveShort('https://spotify.link/abc', next: (_) async {
      asked++;
      return 'https://evil.invalid/x';
    }), isNull);
    expect(asked, 1);
  });
}
