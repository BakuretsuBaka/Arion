import 'package:arion/core/track.dart';
import 'package:arion/services/links.dart';
import 'package:arion/sources/musify.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

void main() {
  test('a Musify list row learns its album from the song’s page', () {
    final row = Track(id: 'musify:1', title: 'Song', artist: 'Band', album: 'Song', origin: TrackOrigin.musify);
    expect(row.albumIsPlaceholder, isTrue);
    final named = MusifySource.onRelease(row, html.parse('<a href="/release/other-9#messages">Other</a>'
        '<a itemprop="inAlbum" href="/release/the-record-5"><meta itemprop="name" content="The Record">The Record</a>'));
    expect((named.album, named.albumId, named.albumIsPlaceholder), ('The Record', '/release/the-record-5', false));
    // Another album linked elsewhere on the page is not this song's.
    expect(MusifySource.onRelease(row, html.parse('<a href="/release/other-9#messages">Other</a>')).album, 'Song');
    // A single really is named after its song.
    expect(MusifySource.onRelease(row, html.parse('<a itemprop="item" href="/release/song-6"><span>Song</span></a>')).albumIsPlaceholder, isFalse);
  });

  test('song and album links are read', () {
    expect(MusicLink.parse('https://musify.club/track/some-artist-some-song-20296'),
        const MusicLink('musify', LinkKind.song, 'https://musify.club/track/some-artist-some-song-20296'));
    expect(MusicLink.parse('https://www.musify.club/release/some-artist-album-1994-1343'),
        const MusicLink('musify', LinkKind.album, '/release/some-artist-album-1994-1343'));
    expect(MusicLink.parse('https://musify.club/track/no-number'), isNull);
    // In the site's other languages.
    for (final language in ['ru', 'en', 'tr', 'de', 'es', 'pl', 'pt']) {
      final page = 'https://musify.club/$language';
      expect(MusicLink.parse('$page/track/some-artist-some-song-20296'),
          const MusicLink('musify', LinkKind.song, 'https://musify.club/track/some-artist-some-song-20296'));
      expect(MusicLink.parse('$page/release/some-album-1343'), MusicLink.parse('https://musify.club/release/some-album-1343'));
      expect(MusicLink.parse('$page/artist/someone-1'), MusicLink.parse('https://musify.club/artist/someone-1'));
      expect(MusicLink.parse('$page/playlist/some-list-7'), MusicLink.parse('https://musify.club/playlist/some-list-7'));
      expect(MusicLink.parse('$page/hits/top100week'), MusicLink.parse('https://musify.club/hits/top100week'));
    }
    expect(MusicLink.parse('https://musify.club/artist/someone-1')?.kind, LinkKind.artist);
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

  test('an artist page is read', () {
    final artist = MusifySource.parseArtistPage(html.parse('<h1 class="entity-title">Some Artist</h1>'), '/artist/some-artist-22')!;
    expect((artist.title, artist.collectionId), ('Some Artist', '/artist/some-artist-22'));
    expect(MusifySource.parseArtistPage(html.parse('<p></p>'), '/artist/x'), isNull);
  });
}
