import 'dart:convert';
import 'dart:io';

import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _run(String text, [String? type]) => {
  'text': text,
  if (type != null)
    'navigationEndpoint': {
      'browseEndpoint': {
        'browseId': 'B$text',
        'browseEndpointContextSupportedConfigs': {'browseEndpointContextMusicConfig': {'pageType': type}},
      },
    },
};

void main() {
  test('radio songs with several artists keep them all and the right album', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic> panel(String id, List<Map<String, dynamic>> byline) => {
      'playlistPanelVideoRenderer': {
        'videoId': id,
        'title': {'runs': [{'text': 'Song $id'}]},
        'longBylineText': {'runs': byline},
        'lengthText': {'runs': [{'text': '3:00'}]},
      },
    };
    final body = {
      'contents': [
        panel('one', [
          _run('Imagine Dragons', 'MUSIC_PAGE_TYPE_ARTIST'), _run(' & '), _run('Lil Baby', 'MUSIC_PAGE_TYPE_ARTIST'),
          _run(' • '), _run('The Album', 'MUSIC_PAGE_TYPE_ALBUM'), _run(' • '), _run('2026'),
        ]),
        // A video: no album, only views.
        panel('two', [_run('Some Band', 'MUSIC_PAGE_TYPE_ARTIST'), _run(' • '), _run('1.2M views'), _run(' • '), _run('2020')]),
      ],
    };
    server.listen((request) => request.response
      ..write(jsonEncode(body))
      ..close());
    final songs = await YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}').radio('x');
    expect(songs[0].artist, 'Imagine Dragons, Lil Baby');
    expect(songs[0].album, 'The Album');
    expect(songs[1].artist, 'Some Band');
    expect(songs[1].album, 'Song two');
  });

  test('uploads in a radio are named by their titles, as a pasted one is', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic> panel(String id, String title, String kind) => {
      'playlistPanelVideoRenderer': {
        'videoId': id,
        'title': {'runs': [{'text': title}]},
        'longBylineText': {'runs': [_run('gsuhz41'), _run(' • '), _run('46K views')]},
        'navigationEndpoint': {'watchEndpoint': {'watchEndpointMusicSupportedConfigs': {'watchEndpointMusicConfig': {'musicVideoType': kind}}}},
      },
    };
    final body = {'contents': [
      panel('up', 'Paper Ferries - Lanterns', 'MUSIC_VIDEO_TYPE_UGC'),
      panel('song', 'Harbour - Lights', 'MUSIC_VIDEO_TYPE_ATV'),
    ]};
    server.listen((request) => request.response
      ..write(jsonEncode(body))
      ..close());
    final songs = await YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}').radio('x');
    expect((songs[0].artist, songs[0].title, songs[0].album), ('Paper Ferries', 'Lanterns', 'Lanterns'));
    // A catalogue's own song keeps its name, dash and all.
    expect((songs[1].artist, songs[1].title), ('gsuhz41', 'Harbour - Lights'));
  });
}
