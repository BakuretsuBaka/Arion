import 'package:arion/services/links.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/mailru.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  (String, LinkKind)? p(String url) {
    final l = MusicLink.parse(url);
    return l == null ? null : (l.source, l.kind);
  }

  test('links of every source with pages', () {
    final cases = <String, (String, LinkKind)?>{
      'https://listenfree.in/player/T6kPbW9g': ('listenfree', LinkKind.song),
      'https://listenfree.in/album/123': ('listenfree', LinkKind.album),
      'https://listenfree.in/artist/123': ('listenfree', LinkKind.artist),
      'https://listenfree.in/playlist/123': ('listenfree', LinkKind.playlist),
      'https://listenfree.in/search': null,
      'https://tidal.com/browse/artist/8847': ('hifi', LinkKind.artist),
      'https://music.youtube.com/channel/UCabc': ('youtube', LinkKind.artist),
      'https://soundcloud.com/someone': ('soundcloud', LinkKind.artist),
      'https://soundcloud.com/someone/tracks': ('soundcloud', LinkKind.artist),
      'https://soundcloud.com/someone/sets/a-set': ('soundcloud', LinkKind.playlist),
      'https://soundcloud.com/someone/a-song': ('soundcloud', LinkKind.song),
      'https://soundcloud.com/discover': null,
      'https://band.bandcamp.com/track/a-song': ('bandcamp', LinkKind.song),
      'https://band.bandcamp.com/album/a-record': ('bandcamp', LinkKind.album),
      'https://band.bandcamp.com/': ('bandcamp', LinkKind.artist),
      'https://band.bandcamp.com/merch': null,
      'https://audius.co/someone': ('audius', LinkKind.artist),
      'https://audius.co/someone/a-song-1': ('audius', LinkKind.song),
      'https://audius.co/someone/album/a-record-1': ('audius', LinkKind.album),
      'https://audius.co/someone/playlist/mix-1': ('audius', LinkKind.playlist),
      'https://audius.co/trending': null,
      'https://my.mail.ru/music/songs/a-song-2aa655fe6b598292cb33a9911b026204': ('mailru', LinkKind.song),
      'https://m.my.mail.ru/music/artists/Someone': ('mailru', LinkKind.artist),
      'https://my.mail.ru/music/albums/Someone-Record-2001-123': ('mailru', LinkKind.album),
      'https://my.mail.ru/music/playlists/mix-123': ('mailru', LinkKind.playlist),
      'https://my.mail.ru/music/search/x': null,
    };
    cases.forEach((url, expected) => expect(p(url), expected, reason: url));
  });

  test('a Bandcamp artist page lists its releases', () {
    final found = BandcampSource.parseArtistPage(
      '<meta property="og:site_name" content="Band"><ol>'
      '<li class="music-grid-item"><a href="/album/one"><img data-original="https://a.invalid/1.jpg" src="x.gif"><p class="title">One<br><span>Guest</span></p></a></li></ol>',
      'https://band.bandcamp.com/music',
    )!;
    expect(found.artist.title, 'Band');
    final one = found.releases.single;
    expect((one.title, one.collectionId, one.artUrl), ('One', 'https://band.bandcamp.com/album/one', 'https://a.invalid/1.jpg'));
  });

  test('a Mail.ru song page is read', () {
    const file = '2aa655fe6b598292cb33a9911b026204';
    final t = MailRuSource.songOnPage('x "track": {"file":"$file","url":"//moosic.my.mail.ru/file/a.mp3","name":"A \\"song\\"","author":"Someone"}', file)!;
    expect((t.id, t.title, t.artist, t.uri), ('mailru:$file', 'A "song"', 'Someone', 'https://moosic.my.mail.ru/file/a.mp3'));
    expect(MailRuSource.songOnPage('<html></html>', file), isNull);
  });

  test('a Mail.ru album page lists its songs in order', () {
    String row(String file, String name) => '<script class="data-song" type="text/plain">{"file":"$file","url":"//moosic.my.mail.ru/file/$file.mp3","name":"$name","author":"Someone","durationInSeconds":"100"}</script>';
    final (name, tracks) = MailRuSource.listOnPage('<meta name="og:title" content="Someone - A Record (2001)">${row('a1', 'One')}${row('b2', 'Two')}', album: true);
    expect(name, 'A Record');
    expect([for (final t in tracks) (t.title, t.album, t.trackNumber, t.year)], [('One', 'A Record', 1, 2001), ('Two', 'A Record', 2, 2001)]);
  });

  test('a SoundCloud set keeps its name and skips unreadable songs', () {
    final (name, tracks) = SoundCloudSource(YtDlp()).listOf({
      'title': 'A set',
      'entries': [
        {'id': 1, 'title': 'One', 'uploader': 'Someone', 'webpage_url': 'https://soundcloud.com/someone/one'},
        null,
        {'id': 2},
      ],
    }, artist: false);
    expect(name, 'A set');
    expect(tracks.single.title, 'One');
  });
}
