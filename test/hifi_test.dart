import 'dart:convert';
import 'dart:io';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/hls.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/services/links.dart';
import 'package:arion/sources/api_host_pool.dart';
import 'package:arion/sources/hifi.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _primary = 'https://hifi.example/api';
const _mirror = 'https://mirror.example';
const _audio = 'https://example.audio.tidal.com';
const _playlist = '626d146b-04f6-4936-bbf6-a65318f740a1';
const _song = {
  'id': 123,
  'title': 'A song',
  'artists': [
    {'name': 'An artist'},
  ],
  'album': {'id': 99, 'title': 'An album'},
  'duration': 210,
  'trackNumber': 1,
};
final _track = Track(
  id: 'hifi:123',
  uri: 'hifi:123',
  title: 'A song',
  origin: TrackOrigin.hifi,
);

String _manifest(String type, String value, {bool preview = false}) =>
    jsonEncode({
      'data': {
        'assetPresentation': preview ? 'PREVIEW' : 'FULL',
        'manifestMimeType': type,
        'manifest': base64Encode(utf8.encode(value)),
      },
    });

String _direct({bool preview = false}) => _manifest(
  'application/vnd.tidal.bts',
  jsonEncode({
    'mimeType': 'audio/flac',
    'encryptionType': 'NONE',
    'urls': ['$_audio/full.flac?token=signed'],
  }),
  preview: preview,
);

void main() {
  test('search fails over and stores a stable Tidal identity', () async {
    final attempts = <Uri>[];
    final source = HifiSource(
      server: () => _primary,
      mirrors: [_mirror],
      fetch: (uri) async {
        attempts.add(uri);
        if (uri.host == 'hifi.example') throw SourceHttpException(uri, 503);
        return jsonEncode({
          'data': {
            'items': [_song],
          },
        });
      },
    );

    final result = (await source.search('an artist & a song')).single;
    final track = result.track!;
    expect(attempts.map((uri) => uri.path), ['/api/search/', '/search/']);
    expect(attempts.last.queryParameters, {'s': 'an artist & a song'});
    expect(track.toJson()['uri'], 'hifi:123');
    expect(trackFromExternalJson(track.toJson())?.id, track.id);
    expect(
      trackFromExternalJson({...track.toJson(), 'uri': 'hifi:321'}),
      isNull,
    );
    expect(track.albumId, '99');
    expect(albumLink([track]), 'https://tidal.com/browse/album/99');
    expect(track.duration, const Duration(minutes: 3, seconds: 30));
  });

  test('albums and playlists expand nested track rows', () async {
    final routes = <String>[];
    final source = HifiSource(
      mirrors: [_mirror],
      fetch: (uri) async {
        routes.add(uri.path);
        final container = {
          'numberOfTracks': 1,
          'items': [
            {'type': 'track', 'item': _song},
          ],
        };
        return jsonEncode(
          uri.path == '/album/'
              ? {'data': container}
              : {
                  'playlist': {'numberOfTracks': 1},
                  'items': container['items'],
                },
        );
      },
    );
    expect((await source.album('99')).single.id, 'hifi:123');
    expect((await source.playlist(_playlist)).single.id, 'hifi:123');
    expect(routes, ['/album/', '/playlist/']);
  });

  test(
    'playback skips HTTP 200 previews and asks for the chosen quality',
    () async {
      final requests = <Uri>[];
      final source = HifiSource(
        server: () => _primary,
        preferFlac: () => true,
        mirrors: [_mirror],
        fetch: (uri) async {
          requests.add(uri);
          return _direct(preview: uri.host == 'hifi.example');
        },
      );

      final stream = await source.stream(_track);
      expect(requests.map((uri) => uri.host), [
        'hifi.example',
        'mirror.example',
      ]);
      expect(requests.first.queryParameters, {
        'id': '123',
        'quality': 'HI_RES_LOSSLESS',
      });
      expect(stream.url, '$_audio/full.flac?token=signed');
      expect(stream.extension, 'flac');
    },
  );

  test(
    'a preview-only source fails instead of returning partial audio',
    () async {
      final source = HifiSource(
        mirrors: [_mirror],
        fetch: (_) async => _direct(preview: true),
      );
      await expectLater(source.stream(_track), throwsStateError);
    },
  );

  test(
    'queued playback polls the same host and ignores remote poll URLs',
    () async {
      final attempts = <Uri>[];
      const requestId = '596d6040cad14a04a86aa774d620e693';
      final source = HifiSource(
        server: () => _primary,
        mirrors: const [],
        fetch: (uri) async {
          attempts.add(uri);
          if (uri.path.endsWith('/track/')) {
            return jsonEncode({
              'status': 'pending',
              'requestId': requestId,
              'statusUrl': 'https://unexpected.example/collect',
            });
          }
          return _direct();
        },
      );

      expect((await source.stream(_track)).extension, 'flac');
      expect(attempts.map((uri) => uri.host), ['hifi.example', 'hifi.example']);
      expect(attempts.last.path, '/api/playback/requests/$requestId');
    },
  );

  test(
    'DASH fragments are joined in order and exposed as a local M4A',
    () async {
      final tmp = await Directory.systemTemp.createTemp('arion-hifi-');
      addTearDown(() => tmp.delete(recursive: true));
      final requested = <String>[];
      final joiner = HlsFlattener(
        tmp,
        client: MockClient((req) async {
          requested.add(req.url.path);
          return http.Response(req.url.path, 200);
        }),
      );
      final source = HifiSource(
        mirrors: [_mirror],
        joinSegments: joiner.joinMp4Segments,
        fetch: (_) async => _manifest('application/dash+xml', '''
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011"><Period><AdaptationSet>
          <Representation codecs="flac"><SegmentTemplate startNumber="3"
              initialization="$_audio/init.mp4"
              media="$_audio/\$Number\$.mp4?one=1&amp;two=2">
            <SegmentTimeline><S d="44100" r="2"/></SegmentTimeline>
          </SegmentTemplate></Representation>
        </AdaptationSet></Period></MPD>
      '''),
      );

      final result = await source.stream(_track);
      expect(result.extension, 'm4a');
      expect(
        requested,
        unorderedEquals(['/init.mp4', '/3.mp4', '/4.mp4', '/5.mp4']),
      );
      expect(
        await File.fromUri(Uri.parse(result.url)).readAsString(),
        '/init.mp4/3.mp4/4.mp4/5.mp4',
      );

      final downloads = DownloadService(
        StreamResolver(
          MusifySource(),
          YtDlp(),
          KhinsiderSource(),
          hifi: source,
        ),
      );
      addTearDown(downloads.dispose);
      final destination = await Directory('${tmp.path}/copy').create();
      final file = await downloads.fetchCopy(_track, destination);
      expect(file.path, endsWith('.m4a'));
      expect(await file.readAsString(), '/init.mp4/3.mp4/4.mp4/5.mp4');
      expect(requested, hasLength(4));
    },
  );

  test('Tidal links route to the HiFi track, album and playlist', () {
    expect(
      MusicLink.parse('https://tidal.com/browse/track/123'),
      const MusicLink('hifi', LinkKind.song, '123'),
    );
    expect(
      MusicLink.parse('https://listen.tidal.com/album/99'),
      const MusicLink('hifi', LinkKind.album, '99'),
    );
    expect(
      MusicLink.parse('https://www.tidal.com/browse/playlist/$_playlist'),
      const MusicLink('hifi', LinkKind.playlist, _playlist),
    );
  });
}
