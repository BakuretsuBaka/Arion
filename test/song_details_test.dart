import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/song_details.dart';
import 'package:flutter_test/flutter_test.dart';

final song = Track(
  id: 'mailru:1',
  title: 'Get Lucky',
  artist: 'Daft Punk',
  album: 'Get Lucky',
  origin: TrackOrigin.mailru,
  duration: Duration(seconds: 369),
  artUrl: 'https://avt-8.foto.mail.ru/community/daft_punk/_avatarbig',
);

Map<String, Object?> release(String album, {String? by, String date = '2013-05-17', int ms = 369000, String title = 'Get Lucky'}) => {
  'trackName': title,
  'artistName': 'Daft Punk',
  'collectionName': album,
  'collectionArtistName': ?by,
  'releaseDate': '${date}T07:00:00Z',
  'trackTimeMillis': ms,
  'trackNumber': 8,
  'artworkUrl100': 'https://is1.mzstatic.com/$album/100x100bb.jpg',
};

void main() {
  test('the real album and cover replace the stand-ins, own release first', () async {
    final details = SongDetails(
      spacing: Duration.zero,
      get: (_) async => jsonEncode({
        'results': [
          release('Hits 2013', by: 'Various Artists', date: '2013-01-01'),
          release('Random Access Memories'),
          release('Remixes', title: 'Get Lucky (Remix)', date: '2012-01-01'),
        ],
      }),
    );
    final full = await details.complete(song);
    expect([full.album, full.year, full.trackNumber], ['Random Access Memories', 2013, 8]);
    expect(full.artUrl, 'https://is1.mzstatic.com/Random Access Memories/600x600bb.jpg');
  });

  test('a Musify download gets the large cover, or keeps its own', () async {
    const own = 'https://musify.club/small.jpg';
    final track = Track(id: 'm', title: 'Get Lucky', artist: 'Daft Punk', album: 'Random Access Memories', origin: TrackOrigin.musify, artUrl: own);
    final sharp = SongDetails(sharpCover: (artist, title, album) async => 'https://example.com/$title/1000x1000bb.jpg');
    expect((await sharp.complete(track)).artUrl, 'https://example.com/Get Lucky/1000x1000bb.jpg');
    final none = SongDetails(sharpCover: (_, _, _) async => null);
    expect((await none.complete(track)).artUrl, own);
  });

  test("Mail.ru's own album cover is kept", () async {
    const own = 'https://content-1.foto.my.mail.ru/community/x/_musicplaylistcover/i-1.jpg';
    var asked = 0;
    final details = SongDetails(spacing: Duration.zero, get: (_) async {
      asked++;
      return jsonEncode({'results': [release('Random Access Memories')]});
    });
    final complete = song.copyWith(album: 'Random Access Memories', artUrl: own);
    expect(await details.complete(complete), same(complete));
    expect(asked, 0);
    // No album named: it is looked up, the cover still stays.
    final full = await details.complete(song.copyWith(artUrl: own));
    expect([full.album, full.artUrl], ['Random Access Memories', own]);
  });

  test('guest credits written differently still match', () {
    const title = 'Get Lucky (Feat. Pharrell Williams)';
    final upload = song.copyWith(artist: 'Daft Punk feat. Pharrell Williams', title: title, album: title);
    final found = SongDetails.match(upload, [release('Random Access Memories', title: 'Get Lucky (feat. Pharrell Williams & Nile Rodgers)')]);
    expect(found?.album, 'Random Access Memories');
  });

  test('without a match, or with the lookup down, the song stays as it was', () async {
    final other = SongDetails(spacing: Duration.zero, get: (_) async => jsonEncode({'results': [release('Other', title: 'Elsewhere')]}));
    expect(await other.complete(song), same(song));
    // Another edit of the song: its cover, but not a claim about the album.
    final edit = SongDetails.match(song, [release('Edit', ms: 240000)]);
    expect([edit?.album, edit?.artUrl?.contains('Edit')], ['Get Lucky', true]);
    final down = SongDetails(spacing: Duration.zero, get: (_) async => throw Exception('HTTP 403'));
    expect(await down.complete(song), same(song));
  });
}
