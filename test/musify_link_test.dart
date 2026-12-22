import 'package:arion/services/links.dart';
import 'package:arion/sources/musify.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

void main() {
  test('song and album links are read', () {
    expect(MusicLink.parse('https://musify.club/track/some-artist-some-song-20296'),
        const MusicLink('musify', LinkKind.song, 'https://musify.club/track/some-artist-some-song-20296'));
    expect(MusicLink.parse('https://www.musify.club/release/some-artist-album-1994-1343'),
        const MusicLink('musify', LinkKind.album, '/release/some-artist-album-1994-1343'));
    expect(MusicLink.parse('https://musify.club/track/no-number'), isNull);
    expect(MusicLink.parse('https://musify.club/artist/someone-1'), isNull);
  });

  test("a song's own page gives the song", () {
    final page = html.parse('''
<meta itemprop="duration" content="PT04M02S" />
<div class="track_page" data-artist="Some Artist" data-name="Some Song">
  <div data-track-id="20296"><button data-art="https://40s.musify.club/img/69/1/2.jpg"></button></div>
</div>''');
    final t = MusifySource.parseTrackPage(page, 'https://musify.club/track/x-20296')!;
    expect((t.id, t.title, t.artist, t.duration), ('musify:20296', 'Some Song', 'Some Artist', const Duration(minutes: 4, seconds: 2)));
    expect(t.artUrl, 'https://40s.musify.club/img/69/1/2.jpg');
    expect(MusifySource.parseTrackPage(html.parse('<h1>Not found</h1>'), 'x'), isNull);
  });

  test("a large album cover is only taken for that very album", () {
    final results = [
      {'artistName': 'Some Artist', 'collectionName': 'Album (Deluxe)', 'artworkUrl100': 'https://a.invalid/d/100x100bb.jpg'},
      {'artistName': 'Some Artist', 'collectionName': 'Album', 'artworkUrl100': 'https://a.invalid/a/100x100bb.jpg'},
    ];
    expect(MusifySource.albumCoverIn(results, 'some artist', 'Album'), 'https://a.invalid/a/1000x1000bb.jpg');
    expect(MusifySource.albumCoverIn(results, 'some artist', 'Other'), isNull);
    expect(MusifySource.albumCoverIn(null, 'some artist', 'Album'), isNull);
  });

  test("a song page's own cover is read, a placeholder is not", () {
    expect(MusifySource.coverOn(html.parse('<meta property="og:image" content="https://a.invalid/img/68/1/2.jpg">')), 'https://a.invalid/img/68/1/2.jpg');
    expect(MusifySource.coverOn(html.parse('<meta property="og:image" content="/images/censored.png">')), isNull);
  });

  test('artist links and their page', () {
    expect(musifyArtistPath('https://musify.club/artist/some-artist-22'), '/artist/some-artist-22');
    expect(musifyArtistPath('https://musify.club/track/a-1'), isNull);
    expect(musifyArtistPath('https://example.com/artist/a-1'), isNull);
    final artist = MusifySource.parseArtistPage(html.parse('<h1 class="entity-title">Some Artist</h1>'), '/artist/some-artist-22')!;
    expect((artist.title, artist.collectionId), ('Some Artist', '/artist/some-artist-22'));
    expect(MusifySource.parseArtistPage(html.parse('<p></p>'), '/artist/x'), isNull);
  });
}
