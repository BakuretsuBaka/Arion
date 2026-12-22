import 'dart:convert';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/replacement.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/zophar.dart';
import 'package:flutter_test/flutter_test.dart';

const zopharPage = 'https://www.zophar.net/music/nintendo-snes-spc/hover-racer';
const khinsiderPage =
    'https://downloads.khinsider.com/game-soundtracks/album/hover-racer-snes-gamerip';
const cover =
    'https://fi.zophar.net/soundcovers/nintendo-snes-spc/thumbs_large/hover-racer.jpg';
const media = 'https://fi.zophar.net/soundfiles/nintendo-snes-spc/hover-racer';

ZopharSource zophar({
  String duration = '1:28',
  String platform = 'Nintendo SNES (SPC)',
}) => ZopharSource(
  fetch: (uri) async {
    if (uri.path == '/music/search') {
      expect(uri.queryParameters['search'], 'Hover Racer');
      return '''
          <div id="gamelistpage"><table id="gamelist">
            <tr><td class="name">Name</td></tr>
            <tr><td class="image"><img src="${cover.replaceFirst('thumbs_large', 'thumbs_small')}"></td>
              <td class="name"><a href="/music/nintendo-snes-spc/hover-racer">Hover Racer</a>
              <span class="alternative_names">Racers in the Sky</span></td>
              <td class="console">$platform</td><td class="year">1993</td></tr>
          </table></div>
        ''';
    }
    if (uri.path == '/music') {
      return '''
          <div id="indexpopular"><div class="gameIcon">
            <a href="/music/nintendo-snes-spc/hover-racer"><img src="$cover"><p>Hover Racer</a>
            <a href="/music/nintendo-snes-spc"><span class="category_name">$platform</span></a></p>
          </div></div>
        ''';
    }
    expect(uri.toString(), zopharPage);
    return '''
        <div id="music_info"><h2>Hover Racer</h2>
          <p><span class="infoname">Console:</span><span class="infodata">$platform</span></p>
          <p><span class="infoname">Release date:</span><span class="infodata">Oct 5th, 1993</span></p>
        </div>
        <table id="tracklist">
          <tr class="trackrow"><td class="name">a Trackside</td><td class="length">$duration</td>
            <td class="download"><a href="$media/01a%20Trackside.mp3">Download</a></td></tr>
          <tr class="trackrow"><td class="name">b Trackside (Hurry)</td><td class="length">$duration</td>
            <td class="download"><a href="$media/01b%20Trackside%20%28Hurry%29.mp3">Download</a></td></tr>
          <tr class="trackrow"><td class="name">Broken link</td>
            <td class="download"><a href="https://example.org/soundfiles/broken.mp3">Download</a></td></tr>
        </table>
      ''';
  },
);

KhinsiderSource khinsider({
  String title = 'Trackside',
  String type = 'Gamerip',
}) => KhinsiderSource(
  fetch: (uri) async {
    if (uri.path == '/api/search') {
      expect(uri.queryParameters['q'], 'Hover Racer');
      return jsonEncode({
        'items': [
          {
            'title': 'Hover Racer',
            'albumType': 'Soundtrack',
            'url':
                'https://downloads.khinsider.com/game-soundtracks/album/hover-racer-soundtrack',
          },
          {'title': 'Hover Racer', 'albumType': type, 'url': khinsiderPage},
        ],
      });
    }
    expect(uri.path, '/api/album');
    expect(uri.queryParameters['url'], khinsiderPage);
    return jsonEncode({
      'name': 'Hover Racer',
      'year': '1993',
      'albumType': type,
      'platforms': [],
      'tracks': [
        {
          'number': 9,
          'title': title,
          'duration': '1:28',
          'url': '$khinsiderPage/09.mp3',
        },
      ],
    });
  },
);

void main() {
  test('a song’s copied link is its MP3, and leads back to the song', () async {
    final songs = await zophar().album(zopharPage);
    final hurry = songs[1];
    final link = ZopharSource.shareLink(hurry)!;
    expect(link, '$media/01b%20Trackside%20(Hurry).mp3');
    // As copied, as the site writes it, and the FLAC: all the same song.
    for (final address in [link, '$media/01b%20Trackside%20%28Hurry%29.mp3', '$media/01b%20Trackside%20%28Hurry%29.flac']) {
      expect(MusicLink.parse(address), MusicLink('zophar', LinkKind.song, link), reason: address);
      final found = await zophar().song(address);
      expect((found?.id, found?.album, found?.artUrl != null), (hurry.id, 'Hover Racer', hurry.artUrl != null), reason: address);
    }
    expect(MusicLink.parse(cover), isNull);
  });

  test(
    'opens game search, Discover and native links with playable MP3 tracks',
    () async {
      final source = zophar();
      final hit = (await source.searchAlbums('Hover Racer')).single;
      expect(
        (hit.title, hit.subtitle, hit.artUrl),
        ('Hover Racer', 'Nintendo SNES (SPC) • 1993', cover),
      );
      final shelves = await source.discover();
      expect(shelves.single.items.single.collectionId, zopharPage);
      final tracks = await source.expand(hit);
      expect(tracks.map((track) => track.title), [
        'Trackside',
        'Trackside (Hurry)',
      ]);
      final first = tracks.first;
      expect(first.uri, '$media/01a%20Trackside.mp3');
      expect(first.duration, const Duration(seconds: 88));
      expect(
        (first.origin, first.downloadExtension, first.gameRipPlatform),
        (TrackOrigin.zophar, 'mp3', 'snes'),
      );
      expect(first.artUrl, cover);
      expect(albumLink(tracks), zopharPage);
      expect(
        MusicLink.parse('$zopharPage?utm_source=example'),
        const MusicLink('zophar', LinkKind.album, zopharPage),
      );
      expect(
        MusicLink.parse('https://www.zophar.net/music/developer/hover-racer'),
        isNull,
      );
      expect(trackFromExternalJson(first.toJson())?.gameRipPlatform, 'snes');
      expect(
        trackFromExternalJson({
          ...first.toJson(),
          'uri': 'https://example.org/soundfiles/a.mp3',
        }),
        isNull,
      );
    },
  );

  test(
    'repairs the same recording in both directions even without artist credits',
    () async {
      final zopharSource = zophar();
      final khinsiderSource = khinsider();
      final zopharTrack = (await zopharSource.album(zopharPage)).first;
      final khinsiderTrack = (await khinsiderSource.album(
        khinsiderPage,
      )).single;
      expect(zopharTrack.artist, 'Unknown artist');
      expect(khinsiderTrack.trackNumber, 9);
      expect(khinsiderTrack.gameRipPlatform, 'snes');
      expect(
        (await findReplacement(zopharTrack, [khinsiderSource]))?.id,
        khinsiderTrack.id,
      );
      final savedBeforePlatformMetadata = Track.fromJson(
        khinsiderTrack.toJson()..remove('gameRipPlatform'),
      );
      expect(
        (await findReplacement(savedBeforePlatformMetadata, [
          zopharSource,
        ]))?.id,
        zopharTrack.id,
      );
      expect(await findReplacement(zopharTrack, [zopharSource]), isNull);
    },
  );

  test(
    'keeps ports, remixes, similarly named variants and different lengths separate',
    () async {
      final zopharTrack = (await zophar().album(zopharPage)).first;
      final khinsiderTrack = (await khinsider().album(khinsiderPage)).single;
      expect(
        await findReplacement(zopharTrack, [
          khinsider(title: 'Trackside (Hurry)'),
        ]),
        isNull,
      );
      expect(
        await findReplacement(zopharTrack, [khinsider(type: 'Arrangement')]),
        isNull,
      );
      expect(
        await findReplacement(khinsiderTrack, [zophar(duration: '2:03')]),
        isNull,
      );
      expect(
        await findReplacement(khinsiderTrack, [
          zophar(platform: 'Nintendo NES (NSF)'),
        ]),
        isNull,
      );
    },
  );
}
