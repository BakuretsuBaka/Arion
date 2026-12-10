import 'package:arion/services/deezer_catalog.dart';
import 'package:arion/services/song_details.dart';
import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/sources/audius.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/mailru.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Bandcamp, Audius and Lucida are off until switched on', () async {
    SharedPreferences.setMockInitialValues({'disabledSources': ['musify']});
    final settings = SettingsService(await SharedPreferences.getInstance());
    for (final id in ['bandcamp', 'audius', 'lucida']) {
      expect(settings.sourceEnabled(id), isFalse, reason: id);
    }
    expect(settings.sourceEnabled('mailru'), isTrue);
    expect(settings.sourceEnabled('saavn'), isTrue);
    expect(settings.sourceEnabled('musify'), isFalse);
    settings.setSourceEnabled('audius', true);
    expect(settings.sourceEnabled('audius'), isTrue);
    settings.setSourceEnabled('audius', false);
    expect(settings.sourceEnabled('audius'), isFalse);
  });

  test('a Bandcamp album page gives its streamable songs, which are not downloadable', () {
    const html = '<script data-tralbum="{&quot;item_type&quot;:&quot;album&quot;,&quot;artist&quot;:&quot;A &amp; B&quot;,'
        '&quot;art_id&quot;:7,&quot;album_release_date&quot;:&quot;29 Apr 2016 00:00:00 GMT&quot;,&quot;current&quot;:{&quot;title&quot;:&quot;Record&quot;},'
        '&quot;trackinfo&quot;:[{&quot;title&quot;:&quot;One&quot;,&quot;track_id&quot;:1,&quot;track_num&quot;:1,&quot;duration&quot;:61.5,'
        '&quot;title_link&quot;:&quot;/track/one&quot;,&quot;file&quot;:{&quot;mp3-128&quot;:&quot;https://t4.bcbits.com/x&quot;}},'
        '{&quot;title&quot;:&quot;Buy me&quot;,&quot;track_id&quot;:2,&quot;title_link&quot;:&quot;/track/two&quot;,&quot;file&quot;:null}]}"></script>';
    const page = 'https://band.bandcamp.com/album/record';
    final tracks = BandcampSource.tracksOf(BandcampSource.pageData(html), page);
    final t = tracks.single;
    expect([t.title, t.artist, t.album, t.year, t.uri], ['One', 'A & B', 'Record', 2016, 'bandcamp:https://band.bandcamp.com/track/one']);
    expect(t.isDownloadable, isTrue);
    expect(BandcampSource.isPage('https://bandcamp.com.attacker.example/x'), isFalse);
  });

  test('Mail.ru links are made https and others are dropped', () {
    final tracks = MailRuSource.tracksOf([
      {
        'MusicData': [
          {'File': 'abc1', 'Name': 'Song &amp; Dance', 'Author': 'X', 'Album': 'None', 'URL': '//moosic.my.mail.ru/file/abc1.mp3', 'DurationInSeconds': '90'},
          {'File': 'abc2', 'Name': 'Elsewhere', 'Author': 'X', 'URL': 'http://attacker.example/a.mp3'},
        ],
      },
    ]);
    final t = tracks.single;
    expect([t.title, t.album, t.uri], ['Song & Dance', 'Song & Dance', 'https://moosic.my.mail.ru/file/abc1.mp3']);
  });

  Track upload(String id, String title, int seconds, {String? album}) => Track(
    id: 'mailru:$id',
    title: title,
    artist: 'XXXTENTACION',
    album: album ?? title,
    origin: TrackOrigin.mailru,
    duration: Duration(seconds: seconds),
    uri: 'https://moosic.my.mail.ru/file/$id.mp3',
  );

  Future<String> deezer(Uri uri) async => uri.path == '/search'
      ? '{"data":[{"title":"Revenge","duration":120,"artist":{"name":"XXXTentacion"},'
            '"album":{"id":7,"title":"17","cover_xl":"https://cdn.example/17.jpg"}}]}'
      : '{"data":[{"title":"Jocelyn Flores","duration":119,"artist":{"name":"XXXTentacion"}},'
            '{"title":"Revenge","duration":120,"artist":{"name":"XXXTentacion"}},'
            '{"title":"Nobody Has This","duration":100,"artist":{"name":"XXXTentacion"}}]}';

  test('a Mail.ru cover is only taken from the same artist and title', () async {
    final catalog = DeezerCatalog(get: deezer);
    expect((await catalog.albumOf(upload('a', 'Revenge', 121)))?.cover, 'https://cdn.example/17.jpg');
    expect(await catalog.albumOf(upload('b', 'Something else', 120)), isNull);
    // A cut or padded upload still gets the cover.
    expect((await catalog.albumOf(upload('c', 'Revenge', 200)))?.id, 7);
  });

  test('list covers fall back from Deezer to Apple, then keep what Mail.ru sent', () async {
    final asked = <String>[];
    final details = SongDetails(
      spacing: Duration.zero,
      get: (uri) async {
        asked.add(uri.host);
        if (uri.host == 'api.deezer.com') return '{"data":[]}';
        return '{"results":[{"trackName":"Revenge","artistName":"XXXTENTACION","collectionName":"17",'
            '"trackTimeMillis":120000,"artworkUrl100":"https://a.example/100x100bb.jpg"}]}';
      },
    );
    final photo = upload('p', 'Revenge', 120).copyWith(artUrl: 'https://filed.my.mail.ru/x/_avatarbig');
    expect(SongDetails.needsCover(photo), isTrue);
    expect(await details.listCover(photo), 'https://a.example/600x600bb.jpg');
    expect(asked, ['api.deezer.com', 'itunes.apple.com']);
    expect(details.knownCover(photo), 'https://a.example/600x600bb.jpg');
    expect(await details.listCover(upload('q', 'Unknown song', 100)), isNull);
  });

  test('a Mail.ru album is the catalog list filled with uploads', () async {
    final clicked = upload('r', 'Revenge', 120, album: '17');
    final source = MailRuSource(
      catalog: DeezerCatalog(get: deezer),
      find: (query) async => [upload('x', 'Jocelyn Flores', 150), upload('j', 'Jocelyn Flores', 119), upload('r2', 'Revenge', 120)],
    );
    final album = await source.albumOf(clicked);
    expect([for (final t in album) t.id], ['mailru:j', 'mailru:r']);
    expect([for (final t in album) t.trackNumber], [1, 2]);
    expect(album.every((t) => t.album == '17' && t.artUrl == 'https://cdn.example/17.jpg'), isTrue);
  });

  test('Audius leaves out songs that must be bought', () {
    expect(AudiusSource.track({'id': 'a1', 'title': 'Paid', 'is_stream_gated': true}), isNull);
    expect(AudiusSource.track({'id': 'a1', 'title': 'Free'})?.uri, 'https://api.audius.co/v1/tracks/a1/stream');
  });

  test('shared songs of the new sources are checked', () {
    Track? read(String origin, String uri) =>
        trackFromExternalJson({'id': '$origin:1', 'origin': origin, 'title': 'T', 'uri': uri});
    expect(read('bandcamp', 'bandcamp:https://band.bandcamp.com/track/x'), isNotNull);
    expect(read('audius', 'https://api.audius.co/v1/tracks/a1/stream'), isNotNull);
    expect(read('mailru', 'https://moosic.my.mail.ru/file/a.mp3'), isNotNull);
    expect(read('bandcamp', 'bandcamp:https://attacker.example/'), isNull);
    expect(read('audius', 'https://attacker.example/a.mp3'), isNull);
    expect(read('mailru', 'http://moosic.my.mail.ru/file/a.mp3'), isNull);
  });
}
