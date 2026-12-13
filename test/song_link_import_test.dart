import 'dart:convert';

import 'package:arion/services/playlist_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const spotify = 'https://open.spotify.com/intl-de/track/6rqhFgbbKwnb9MLmUQDhG6?si=x';
  const deezer = 'https://www.deezer.com/en/track/3135556';
  const apple = 'https://music.apple.com/de/album/name/1559523357?i=1559523359';

  test('song links are told apart from playlists and albums', () {
    for (final link in [spotify, deezer, apple, 'https://music.apple.com/us/song/name/1559523359']) {
      expect((PlaylistImport.isSongLink(link), PlaylistImport.isImportLink(link)), (true, false), reason: link);
    }
    for (final link in ['https://open.spotify.com/album/x', 'https://www.deezer.com/en/playlist/1', 'https://music.apple.com/de/album/name/1559523357']) {
      expect((PlaylistImport.isSongLink(link), PlaylistImport.isImportLink(link)), (false, true), reason: link);
    }
    expect(PlaylistImport.isSongLink('https://open.spotify.com/artist/x'), isFalse);
  });

  test('title, artist and length are read from each', () async {
    final page = jsonEncode({
      'props': {'pageProps': {'state': {'data': {'entity': {'name': 'Speak To Me', 'artists': [{'name': 'Pink Floyd'}], 'duration': 64333}}}}},
    });
    final a = await PlaylistImport.songFromLink(spotify, get: (_) async => '<script id="__NEXT_DATA__" type="application/json">$page</script>');
    expect((a.title, a.artist, a.duration), ('Speak To Me', 'Pink Floyd', const Duration(milliseconds: 64333)));
    final b = await PlaylistImport.songFromLink(deezer, get: (_) async => jsonEncode({'title': 'Harder', 'artist': {'name': 'Daft Punk'}, 'duration': 226}));
    expect((b.title, b.artist, b.duration), ('Harder', 'Daft Punk', const Duration(seconds: 226)));
    Uri? asked;
    final c = await PlaylistImport.songFromLink(apple, get: (uri) async {
      asked = uri;
      return jsonEncode({'results': [{'trackName': 'Song', 'artistName': 'Band', 'trackTimeMillis': 214720}]});
    });
    expect((c.title, c.artist), ('Song', 'Band'));
    expect(asked!.queryParameters, {'id': '1559523359', 'country': 'de'});
  });

  test('an unknown song is an error', () async {
    await expectLater(PlaylistImport.songFromLink(deezer, get: (_) async => '{"error": {}}'), throwsA(isA<ImportException>()));
  });
}
