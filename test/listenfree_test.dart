import 'dart:convert';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/sources/api_host_pool.dart';
import 'package:arion/sources/listenfree.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> song({String id = 'Pf5IqYMQ', Object? downloads}) => {
  'id': id,
  'name': 'Closer',
  'duration': 249,
  'year': '2016',
  'explicitContent': false,
  'url': 'https://www.jiosaavn.com/song/closer/IA5eeAVpemI',
  'album': {'id': '2963522', 'name': 'Collage EP'},
  'artists': {
    'primary': [
      {'name': 'The Chainsmokers'},
    ],
    'featured': [
      {'name': 'Halsey'},
    ],
  },
  'image': [
    {'quality': '150x150', 'url': 'https://c.saavncdn.com/054/Collage-EP-150x150.jpg'},
    {'quality': '500x500', 'url': 'http://c.saavncdn.com/054/Collage-EP-500x500.jpg'},
  ],
  'downloadUrl':
      downloads ??
      [
        for (final k in [12, 48, 96, 160, 320]) {'quality': '${k}kbps', 'url': 'https://aac.saavncdn.com/054/x_$k.mp4'},
      ],
};

String ok(Object data) => jsonEncode({'success': true, 'data': data});

void main() {
  test('a song becomes a track with the wanted quality', () {
    final t = ListenFreeSource.track(song(), quality: 320)!;
    expect(t.id, 'listenfree:Pf5IqYMQ');
    expect(t.origin, TrackOrigin.listenfree);
    expect((t.title, t.artist, t.album), ('Closer', 'The Chainsmokers', 'Collage EP'));
    expect(t.uri, 'https://aac.saavncdn.com/054/x_320.mp4');
    expect(t.duration, const Duration(seconds: 249));
    expect(t.artUrl, 'https://c.saavncdn.com/054/Collage-EP-500x500.jpg');
    expect((t.year, t.albumId, t.downloadExtension), (2016, '2963522', 'm4a'));
  });

  test('the nearest quality is used when the wanted one is missing', () {
    String? uri(int want, List<int> have) => ListenFreeSource.streamOf([for (final k in have) {'quality': '${k}kbps', 'url': 'https://x.invalid/$k'}], want);
    expect(uri(160, [96, 320]), 'https://x.invalid/96');
    expect(uri(96, [160, 320]), 'https://x.invalid/160');
    expect(uri(320, [12, 48]), 'https://x.invalid/48');
    expect(uri(160, []), isNull);
  });

  test('a song without a stream is left out', () {
    expect(ListenFreeSource.track(song(downloads: []), quality: 160), isNull);
  });

  test('its songs are saved and loaded back', () {
    final t = ListenFreeSource.track(song(), quality: 160)!;
    final back = trackFromExternalJson(jsonDecode(jsonEncode(t.toJson())));
    expect(back?.id, t.id);
    expect(back?.origin, TrackOrigin.listenfree);
  });

  test('the next server is asked when one fails, and remembered', () async {
    final asked = <String>[];
    final source = ListenFreeSource(
      hosts: ['https://one.invalid/api', 'https://two.invalid/api'],
      fetch: (uri) async {
        asked.add(uri.host);
        if (uri.host == 'one.invalid') throw Exception('down');
        return ok({'results': [song()]});
      },
    );
    final found = await source.search('closer');
    expect(found.single.track?.title, 'Closer');
    expect(asked, ['one.invalid', 'two.invalid']);
    asked.clear();
    await source.search('closer');
    expect(asked, ['two.invalid']);
  });

  test('every server failing is an error', () async {
    final source = ListenFreeSource(hosts: ['https://one.invalid/api'], fetch: (_) async => jsonEncode({'success': false, 'message': 'busy'}));
    await expectLater(source.search('x'), throwsException);
  });

  test('falls through to the public catalog servers for a playable song', () async {
    final asked = <String>[];
    final source = ListenFreeSource(fetch: (uri) async {
      expect(uri.path, '/api/search/songs');
      asked.add(uri.host);
      return switch (uri.host) {
        'backend2.listenfree.in' => throw SourceHttpException(uri, 503),
        'backend.listenfree.in' => ok({'results': []}),
        'saavn.bycomsolutions.com' => ok({'results': [song(downloads: [])]}),
        'jiosaavn-api-taupe-phi.vercel.app' => ok({'results': [song()]}),
        _ => throw StateError('Unexpected host: ${uri.host}'),
      };
    });
    final track = (await source.search('Closer')).single.track;
    expect(track?.id, 'listenfree:Pf5IqYMQ');
    expect(asked, [
      'backend2.listenfree.in', 'backend.listenfree.in', 'saavn.bycomsolutions.com', 'jiosaavn-api-taupe-phi.vercel.app',
    ]);
  });

  test('servers that are down are all passed over, down to the last', () async {
    final source = ListenFreeSource(fetch: (uri) async {
      if ('https://${uri.host}/api' != ListenFreeSource.defaultHosts.last) throw SourceHttpException(uri, 402);
      return ok({'results': [song()]});
    });
    expect((await source.search('Closer')).single.track?.title, 'Closer');
  });

  test('a song that working servers don’t have isn’t asked of every one', () async {
    final asked = <String>[];
    final source = ListenFreeSource(fetch: (uri) async {
      asked.add(uri.host);
      if (asked.length == 1) throw SourceHttpException(uri, 402);
      if (asked.length.isOdd) throw SourceHttpException(uri, 404);
      return ok({'results': []});
    });
    expect(await source.search('No Such Song'), isEmpty);
    // One that is down, and four without it.
    expect(asked, hasLength(5));
  });

  test('albums, playlists and artists', () async {
    final source = ListenFreeSource(
      hosts: ['https://one.invalid/api'],
      fetch: (uri) async {
        final p = uri.path;
        if (p.endsWith('/search/albums')) {
          return ok({'results': [{'id': '1', 'name': 'Closer', 'year': 2016, 'artists': {'primary': [{'name': 'The Chainsmokers'}]}, 'image': []}]});
        }
        if (p.endsWith('/search/playlists')) return ok({'results': [{'id': '2', 'name': 'Hits', 'songCount': 30}]});
        if (p.endsWith('/search/artists')) return ok({'results': [{'id': '3', 'name': 'The Weeknd', 'image': [{'url': 'https://static.saavncdn.com/_i/share-image-2.png'}]}]});
        if (p.endsWith('/albums')) return ok({'name': 'Collage EP', 'year': 2015, 'songs': [song(), song(id: 'b')]});
        if (p.endsWith('/playlists')) return ok({'songs': [song()]});
        if (p.endsWith('/artists/3')) {
          return ok({'name': 'The Weeknd', 'topSongs': [song()], 'topAlbums': [{'id': '9', 'name': 'Album', 'year': 2020}], 'singles': [], 'image': [{'url': 'https://static.saavncdn.com/_i/share-image-2.png'}]});
        }
        throw Exception('unexpected ${uri.path}');
      },
    );
    final album = (await source.searchAlbums('closer')).single;
    expect((album.title, album.subtitle, album.collectionType, album.collectionId), ('Closer', 'The Chainsmokers • 2016', 'album', '1'));
    final list = (await source.searchPlaylists('hits')).single;
    expect((list.subtitle, list.collectionType), ('Playlist • 30 songs', 'playlist'));
    final tracks = await source.expand(album);
    expect([for (final t in tracks) (t.album, t.trackNumber)], [('Collage EP', 1), ('Collage EP', 2)]);
    // The album's year, not each song's.
    expect([for (final t in tracks) t.year], [2015, 2015]);
    expect((await source.expand(list)).length, 1);
    final artist = (await source.searchArtists('weeknd')).single;
    expect(artist.kind, ResultKind.artist);
    // JioSaavn's logo is what it sends for an artist without a photo.
    expect(artist.artUrl, isNull);
    final page = await source.artist(artist);
    expect(page.image, isNull);
    expect((page.topSongs.length, page.collections.single.collectionId), (1, '9'));
  });
}
