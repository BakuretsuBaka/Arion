import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/artist_names.dart';
import 'package:arion/services/genre_lookup.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/song_details.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

Track song({String id = 's', String title = 'Real Song', String artist = 'Real Band', Duration? duration, String? artUrl, TrackOrigin origin = TrackOrigin.local}) =>
    Track(id: id, title: title, artist: artist, origin: origin, uri: '/x/$id.mp3', duration: duration, artUrl: artUrl);

void main() {
  group('lyrics from another source', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('arion_lyrics_other'));
    tearDown(() => dir.deleteSync(recursive: true));

    LyricsService service(http.Client client, {bool on = true, List<String>? asked}) => LyricsService(client: client, dir: () async => dir)
      ..otherSources = on
      ..otherSource = (artist, title, duration) async {
        asked?.add('$artist|$title');
        return 'Words from elsewhere';
      };

    test('used when LRCLIB has none, as plain text', () async {
      final asked = <String>[];
      final lyrics = await service(MockClient((_) async => http.Response('[]', 404)), asked: asked).get(song(id: 'a'));
      expect(lyrics?.plain, 'Words from elsewhere');
      expect(lyrics?.synced, isNull);
      expect(asked, ['Real Band|Real Song']);
    });

    test('used when LRCLIB is down, and then not remembered as missing', () async {
      final lyrics = await service(MockClient((_) async => throw const SocketException('down'))).get(song(id: 'b'));
      expect(lyrics?.plain, 'Words from elsewhere');
    });

    test('not asked when LRCLIB has the song, or when switched off', () async {
      final asked = <String>[];
      final hit = jsonEncode({'trackName': 'Real Song', 'duration': 100, 'syncedLyrics': '[00:01.00]Line', 'plainLyrics': 'Line'});
      final got = await service(MockClient((_) async => http.Response(hit, 200)), asked: asked).get(song(id: 'c', duration: const Duration(seconds: 100)));
      expect(got?.synced, isNotEmpty);
      expect(asked, isEmpty);
      expect(await service(MockClient((_) async => http.Response('[]', 404)), on: false, asked: asked).get(song(id: 'd')), isNull);
      expect(asked, isEmpty);
    });

    test('a failing other source leaves it at no lyrics', () async {
      final s = LyricsService(client: MockClient((_) async => http.Response('[]', 404)), dir: () async => dir)
        ..otherSource = (a, t, d) async => throw Exception('blocked');
      expect(await s.get(song(id: 'e')), isNull);
    });
  });

  test('YouTube Music’s lyrics are for the same song only', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic> row(String id, String title, String artist, String length) => {
      'musicResponsiveListItemRenderer': {
        'playlistItemData': {'videoId': id},
        'flexColumns': [
          {'musicResponsiveListItemFlexColumnRenderer': {'text': {'runs': [{'text': title}]}}},
          {'musicResponsiveListItemFlexColumnRenderer': {'text': {'runs': [
            {'text': artist, 'navigationEndpoint': {'browseEndpoint': {'browseEndpointContextSupportedConfigs': {'browseEndpointContextMusicConfig': {'pageType': 'MUSIC_PAGE_TYPE_ARTIST'}}}}},
            {'text': ' • '}, {'text': length},
          ]}}},
        ],
      },
    };
    server.listen((request) async {
      final path = request.uri.path;
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      Object answer = {};
      if (path.endsWith('/search')) {
        answer = {'contents': [row('live', 'Real Song (Live)', 'Real Band', '9:00'), row('other', 'Other Song', 'Real Band', '3:00'), row('right', 'Real Song', 'Real Band', '3:00')]};
      } else if (path.endsWith('/next')) {
        answer = {'tabs': [{'tabRenderer': {'title': 'Up next'}}, {'tabRenderer': {'title': 'Lyrics', 'endpoint': {'browseEndpoint': {'browseId': 'MPLYt_${body['videoId']}'}}}}]};
      } else if (path.endsWith('/browse')) {
        answer = {'contents': {'musicDescriptionShelfRenderer': {'description': {'runs': [{'text': 'Line one\nLine two'}]}, 'footer': {'runs': [{'text': 'Source: Musixmatch'}]}}}};
      }
      request.response
        ..write(jsonEncode(answer))
        ..close();
    });
    final youtube = YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}');
    expect(await youtube.lyricsFor('Real Band', 'Real Song', duration: const Duration(minutes: 3)), 'Line one\nLine two');
    // The only match is 6 minutes longer: another version.
    expect(await youtube.lyricsFor('Real Band', 'Real Song', duration: const Duration(minutes: 9, seconds: 30)), isNull);
    expect(await youtube.lyricsFor('Someone Else', 'Real Song'), isNull);
  });

  test('fyyd’s answer becomes shows, and only those with a feed and a name', () {
    final shows = PodcastSource.parseFyyd(jsonEncode({
      'data': [
        {'title': 'Radiolab', 'xmlURL': 'https://feeds.example.com/radiolab', 'imgURL': 'https://img.example.com/r.jpg', 'author': 'WNYC', 'description': 'Curious.'},
        {'title': 'No feed', 'xmlURL': ''},
        {'title': '  ', 'xmlURL': 'https://feeds.example.com/blank'},
        {'title': 'Odd feed', 'xmlURL': 'file:///etc/passwd'},
        {'title': 'Radiolab again', 'xmlURL': 'https://feeds.example.com/radiolab'},
      ],
    }));
    expect([for (final s in shows) (s.title, s.feedUrl, s.author)], [('Radiolab', 'https://feeds.example.com/radiolab', 'WNYC')]);
    expect(PodcastSource.parseFyyd('not json'), isEmpty);
    expect(PodcastSource.parseFyyd('{"data":"x"}'), isEmpty);
  });

  group('artist names', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('arion_names_other'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('Apple answers when Deezer is down, and only an exact artist counts', () async {
      final asked = <String>[];
      Future<String> get(Uri uri) async {
        asked.add(uri.host);
        if (uri.host == 'api.deezer.com') throw const SocketException('down');
        final term = uri.queryParameters['term']!;
        return jsonEncode({
          'results': [
            {'artistName': term == 'Duo Act & The Band' ? 'Duo Act & The Band' : 'Somebody Else'},
          ],
        });
      }

      final names = ArtistNames(File(p.join(dir.path, 'n.json')), get: get, spacing: Duration.zero);
      names.check('Duo Act & The Band');
      names.check('Solo One & Solo Two');
      await names.idle;
      expect(Track.wholeArtistNames, contains('duo act & the band'));
      expect(Track.notWholeArtistNames, contains('solo one & solo two'));
      expect(asked.toSet(), {'api.deezer.com', 'itunes.apple.com'});
      Track.wholeArtistNames.remove('duo act & the band');
      Track.notWholeArtistNames.remove('solo one & solo two');
    });

    test('with both down nothing is remembered, and a switch turns it all off', () async {
      var down = true;
      final asked = <String>[];
      Future<String> get(Uri uri) async {
        asked.add(uri.host);
        if (down) throw const SocketException('down');
        return jsonEncode({'data': [], 'results': []});
      }

      final names = ArtistNames(File(p.join(dir.path, 'n2.json')), get: get, spacing: Duration.zero);
      names.check('Foo Down & Bar Down');
      await names.idle;
      expect(Track.notWholeArtistNames, isNot(contains('foo down & bar down')));
      down = false;
      names.check('Foo Down & Bar Down');
      await names.idle;
      expect(Track.notWholeArtistNames, contains('foo down & bar down'));
      Track.notWholeArtistNames.remove('foo down & bar down');

      asked.clear();
      names.enabled = false;
      names.check('Never Asked & Nobody');
      await names.idle;
      expect(asked, isEmpty);
    });
  });

  test('genres are not looked up when switched off', () async {
    final dir = Directory.systemTemp.createTempSync('arion_genres_off');
    addTearDown(() => dir.deleteSync(recursive: true));
    final asked = <String>[];
    final lookup = GenreLookup(File(p.join(dir.path, 'g.json')), get: (uri) async {
      asked.add(uri.host);
      return '{"data":[],"results":[]}';
    }, spacing: Duration.zero)..enabled = false;
    lookup.want([song()]);
    await lookup.idle;
    expect(asked, isEmpty);
    expect(lookup.pending, 0);
    lookup.enabled = true;
    lookup.want([song()]);
    await lookup.idle;
    expect(asked, isNotEmpty);
  });

  test('artist photos are not looked up when switched off, saved ones still show', () async {
    final dir = Directory.systemTemp.createTempSync('arion_photos_off');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/a.jpg').writeAsBytesSync([1, 2, 3]);
    File('${dir.path}/index.json').writeAsStringSync(jsonEncode({'files': {'saved artist': 'a.jpg'}, 'checked': {'saved artist': 1}}));
    final asked = <String>[];
    final s = ArtistImageService(YouTubeMusicSource(), lookups: [(name) async { asked.add(name); return null; }])..lookupsEnabled = false;
    await s.load(directory: dir);
    expect(s.pathFor('Saved Artist'), '${dir.path}/a.jpg');
    expect(s.pathFor('New Artist'), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(asked, isEmpty);
    s.lookupsEnabled = true;
    s.pathFor('New Artist');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(asked, ['New Artist']);
    s.dispose();
  });

  test('covers are looked up for any song without one only when asked to', () {
    addTearDown(() => SongDetails.lookupAnyCover = false);
    final bare = song();
    final withArt = song(artUrl: 'https://x.invalid/c.jpg');
    expect(SongDetails.needsCover(bare), isFalse);
    SongDetails.lookupAnyCover = true;
    expect(SongDetails.needsCover(bare), isTrue);
    expect(SongDetails.needsCover(withArt), isFalse);
    expect(SongDetails.needsCover(song(artist: 'Unknown artist')), isFalse);
  });
}
