import 'dart:convert';

import 'package:arion/services/songlink.dart';
import 'package:flutter_test/flutter_test.dart';

String _page({String id = 'amazon|song|B005CZRYPW', Map<String, dynamic>? entity, Map<String, String> links = const {}, String og = ''}) => '''
<html><head>${og.isEmpty ? '' : '<meta property="og:title" content="$og"/>'}</head><body>
<script id="__NEXT_DATA__" type="application/json">${jsonEncode({
  'props': {
    'pageProps': {
      'pageData': {
        'entityUniqueId': id,
        'entityData': ?entity,
        'sections': [
          {
            'links': [
              for (final e in links.entries) {'platform': e.key, 'url': e.value},
              {'platform': 'tidal', 'url': null},
            ],
          },
        ],
      },
    },
  },
})}</script></body></html>''';

void main() {
  setUp(() {
    SongLink.enabled = true;
    SongLink.shareAsSongLink = false;
  });

  test('Amazon, Napster, Pandora, Yandex and song.link links become song.link pages', () {
    String? page(String s) => SongLink.page(s)?.toString();
    // A track's own address is written the way song.link says "song".
    expect(page('https://music.amazon.com/tracks/B005CZRYPW'), 'https://song.link/https://music.amazon.com/albums/B005CZRYPW?trackAsin=B005CZRYPW');
    expect(page('https://music.amazon.de/albums/B0H5M7CDV6?trackAsin=B0H5MFWVQQ&ref=x'), 'https://song.link/https://music.amazon.de/albums/B0H5M7CDV6?trackAsin=B0H5MFWVQQ');
    expect(page('https://music.amazon.com/albums/B0H5M7CDV6'), 'https://song.link/https://music.amazon.com/albums/B0H5M7CDV6');
    expect(page('https://play.napster.com/track/tra.114347355'), 'https://song.link/https://play.napster.com/track/tra.114347355');
    expect(page('https://www.pandora.com/TR:6886856'), 'https://song.link/https://www.pandora.com/TR:6886856');
    expect(page('https://music.yandex.ru/album/215688/track/1710808'), 'https://song.link/https://music.yandex.ru/album/215688/track/1710808');
    expect(page('https://music.amazon.co.uk/tracks/B005CZRYPW'), 'https://song.link/https://music.amazon.co.uk/albums/B005CZRYPW?trackAsin=B005CZRYPW');
    expect(page('https://song.link/s/7tFiyTwD0nx5a1eklYtX2J'), 'https://song.link/s/7tFiyTwD0nx5a1eklYtX2J');
    expect(page('https://album.link/us/i/1440650428'), 'https://song.link/us/i/1440650428');
  });

  test('anything else is left alone', () {
    for (final s in [
      'https://music.amazon.com/artists/B000QK71AG/queen',
      'https://music.amazon.com/playlists/B07PXLLJ7D',
      'https://music.amazon.com/tracks/not-an-id',
      'https://www.amazon.com/dp/B005CZRYPW',
      'https://us.napster.com/playlist/pp.143428764',
      'https://www.pandora.com/artist/queen',
      'https://music.yandex.ru/artist/79215',
      'https://song.link/',
      'https://evil.example/song.link/s/abc',
      'https://music.amazon.com.evil.example/tracks/B005CZRYPW',
      'https://evilnapster.com/track/tra.1',
      'ftp://music.amazon.com/tracks/B005CZRYPW',
      'not a link',
    ]) {
      expect(SongLink.page(s), isNull, reason: s);
    }
  });

  test('nothing is recognised when it is switched off', () {
    expect(SongLink.handles('https://music.amazon.com/tracks/B005CZRYPW'), isTrue);
    SongLink.enabled = false;
    expect(SongLink.handles('https://music.amazon.com/tracks/B005CZRYPW'), isFalse);
  });

  test('a page gives the song, and the same song where Arion can read it', () async {
    final asked = <Uri>[];
    final info = await SongLink.lookup('https://music.amazon.com/tracks/B005CZRYPW', get: (uri) async {
      asked.add(uri);
      return _page(
        entity: {'title': 'Bohemian Rhapsody', 'artistName': 'Queen', 'type': 'song'},
        links: {'amazonMusic': 'https://music.amazon.com/x', 'spotify': 'https://open.spotify.com/track/abc', 'deezer': 'https://www.deezer.com/track/9997018'},
      );
    });
    expect(asked.single.host, 'song.link');
    expect((info.isAlbum, info.title, info.artist, info.other), (false, 'Bohemian Rhapsody', 'Queen', 'https://www.deezer.com/track/9997018'));
  });

  test('albums are told apart, Spotify is the second choice, the page title is the fallback', () async {
    final album = SongLink.parse(_page(
      id: 'amazon|album|B0H5M7CDV6',
      entity: {'title': 'A Night At The Opera', 'artistName': 'Queen'},
      links: {'spotify': 'https://open.spotify.com/album/abc', 'appleMusic': 'https://music.apple.com/us/album/x/1'},
    ));
    expect((album.isAlbum, album.other), (true, 'https://open.spotify.com/album/abc'));
    final titled = SongLink.parse(_page(id: 'napster|song|tra.1', og: 'Rock &amp; Roll by Led Zeppelin'));
    expect((titled.title, titled.artist, titled.other), ('Rock & Roll', 'Led Zeppelin', null));
  });

  test('a page without a song is an error', () {
    expect(() => SongLink.parse('<html>Not Found</html>'), throwsA(anything));
    expect(() => SongLink.parse(_page()), throwsA(anything));
    expect(() => SongLink.parse('<script id="__NEXT_DATA__" type="application/json">{oops</script>'), throwsA(anything));
  });

  test('Copy link gives song.link pages only when asked to, and only for sources it knows', () {
    const yt = 'https://music.youtube.com/watch?v=fJ9rUzIMcZQ';
    expect(SongLink.share(yt), yt);
    expect(SongLink.share(null), isNull);
    SongLink.shareAsSongLink = true;
    expect(SongLink.share(yt), 'https://song.link/$yt');
    expect(SongLink.share('https://music.youtube.com/browse/MPREb_abc'), 'https://song.link/https://music.youtube.com/browse/MPREb_abc');
    expect(SongLink.share('https://soundcloud.com/artist/track'), 'https://song.link/https://soundcloud.com/artist/track');
    expect(SongLink.share('https://tidal.com/browse/track/534050211'), 'https://song.link/https://tidal.com/browse/track/534050211');
    expect(SongLink.share('https://tidal.com/browse/album/534050196'), 'https://song.link/https://tidal.com/browse/album/534050196');
    // Playlists, sets and sources song.link doesn't know stay as they are.
    for (final own in [
      'https://music.youtube.com/playlist?list=PL123',
      'https://music.youtube.com/browse/VLPL123',
      'https://soundcloud.com/artist/sets/mix',
      'https://tidal.com/browse/playlist/0d1e8e3a-1111-2222-3333-444455556666',
      'https://www.jiosaavn.com/song/x/abc',
      'https://musify.club/track/x-1',
      'http://soundcloud.com/artist/track',
    ]) {
      expect(SongLink.share(own), own);
    }
  });
}
