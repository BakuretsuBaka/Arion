import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/replacement.dart';
import 'package:arion/sources/api_host_pool.dart';
import 'package:arion/sources/listenfree.dart';
import 'package:arion/sources/saavn.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

String listenFreeResponse(Object data) => jsonEncode({'success': true, 'data': data});

Map<String, dynamic> listenFreeSong({String id = 'track1', String path = 'recording'}) => {
  'id': id,
  'name': 'Night Drive',
  'duration': 185,
  'url': 'https://www.jiosaavn.com/song/night-drive/song-token',
  'album': {'id': '123', 'name': 'The Album'},
  'artists': {'primary': [{'name': 'The Owls'}]},
  'downloadUrl': [{'quality': '320kbps', 'url': 'https://audio.example/$path.m4a'}],
};

void main() {
  test('a feed song without an artist gets it from its own page', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    const enc = 'ID2ieOjCrwfgWvL5sXl4B1ImC5QfbsDy3oAkJDMbq8VkXOZU65DcFdrDhsTWIRT7u/8vMld9DHecVMFCBmD5/Rw7tS9a8Gtq';
    Map<String, dynamic> song(Map artists, String subtitle) => {
      'id': 'x1', 'token': 'T1', 'type': 'song', 'title': 'Same Name', 'subtitle': subtitle,
      'more_info': {'encrypted_media_url': enc, 'artists': artists, 'album': 'Same Name'},
    };
    server.listen((req) {
      final body = req.uri.path.endsWith('/home')
          ? {'modules': [{'title': 'New Releases', 'items': [for (var i = 0; i < 3; i++) song({'primary': []}, 'Same Name')]}]}
          : song({'primary': [{'name': 'Imagine Dragons'}, {'name': 'LiL Baby'}]}, 'Imagine Dragons - Same Name');
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body))
        ..close();
    });
    final shelves = await SaavnSource(host: 'http://127.0.0.1:${server.port}').discover();
    expect(shelves.single.items.first.track!.artist, 'Imagine Dragons, LiL Baby');
    expect(shelves.single.items.first.subtitle, 'Imagine Dragons, LiL Baby');
  });

  test('keeps the primary shelves during refresh and shows ListenFree when Saavn fails', () async {
    var saavnHealthy = true;
    var backupHealthy = true;
    var enabled = true;
    final asked = <String>[];
    final backup = ListenFreeSource(
      hosts: ['https://listenfree.example/api'],
      fetch: (uri) async {
        if (!backupHealthy) throw const SocketException('ListenFree down');
        final query = uri.queryParameters['query']!;
        asked.add(query);
        return listenFreeResponse({
          'results': [
            {'id': query, 'name': query, 'songCount': 2},
          ],
        });
      },
    );
    final primary = SaavnSource(
      fallback: () => enabled ? backup : null,
      fetch: (uri) async {
        expect(uri.queryParameters['lang'], 'hindi');
        if (!saavnHealthy) throw const SocketException('Saavn down');
        return jsonEncode({
          'modules': [
            {
              'title': 'Saavn shelf',
              'items': [for (final id in ['a', 'b', 'c']) {'type': 'album', 'id': id, 'title': id}],
            },
          ],
        });
      },
    )..language = 'hindi';

    final original = await primary.discover();
    expect(original.single.source, same(primary));
    expect(primary.cachedDiscover, same(original));
    expect(asked, isEmpty);

    saavnHealthy = false;
    final refresh = primary.discover();
    expect(primary.cachedDiscover, same(original));
    final recovered = await refresh;
    expect(recovered.map((shelf) => shelf.title), ['Top Hits', 'Trending Now']);
    expect(recovered.every((shelf) => identical(shelf.source, backup)), isTrue);
    expect(asked, containsAll(['top hindi', 'trending hindi']));

    backupHealthy = false;
    expect(await primary.discover(), same(recovered));
    enabled = false;
    expect(primary.cachedDiscover, isEmpty);
    await expectLater(primary.discover(), throwsA(isA<SocketException>()));
  });

  test('Home tries both native mirrors and returns to Rhythmax when it recovers', () async {
    const primary = 'rthmx.vercel.app';
    const firstMirror = 'jiosaavn-api-eight-sigma.vercel.app';
    const secondMirror = '1280-nine.vercel.app';
    var now = DateTime.utc(2026);
    var primaryPaused = true;
    final asked = <String>[];
    final source = SaavnSource(
      now: () => now,
      fetch: (uri) async {
        expect(uri.path, '/api/home');
        expect(uri.queryParameters['lang'], 'hindi');
        asked.add(uri.host);
        if (uri.host == primary && primaryPaused) {
          throw SourceHttpException(uri, 402, deploymentError: 'DEPLOYMENT_DISABLED');
        }
        if (uri.host == firstMirror) return '{"modules":[]}';
        return jsonEncode({
          'modules': [
            {
              'title': uri.host,
              'items': [for (final id in ['a', 'b', 'c']) {'type': 'album', 'id': id, 'title': id}],
            },
          ],
        });
      },
    )..language = 'hindi';

    final mirrored = await source.discover();
    expect(mirrored.single.title, secondMirror);
    expect(mirrored.single.source, same(source));
    expect(asked, [primary, firstMirror, secondMirror]);

    asked.clear();
    primaryPaused = false;
    expect((await source.discover()).single.title, secondMirror);
    expect(asked, [firstMirror, secondMirror]);

    asked.clear();
    now = now.add(ApiHostPool.cooldown);
    expect((await source.discover()).single.title, primary);
    expect(asked, [primary]);
  });

  test('a missing item does not cool down the preferred Saavn host', () async {
    final asked = <String>[];
    final source = SaavnSource(fetch: (uri) async {
      asked.add(uri.host);
      if (uri.path == '/api/song') throw SourceHttpException(uri, 404);
      return '{"results":[{"id":"123","token":"album-token","title":"The Album"}]}';
    });

    await expectLater(source.song('missing'), throwsA(isA<SourceHttpException>()));
    expect(asked, [
      'rthmx.vercel.app', 'jiosaavn-api-eight-sigma.vercel.app', '1280-nine.vercel.app',
    ]);
    asked.clear();
    final album = (await source.searchAlbums('the album')).single;
    expect((album.title, album.collectionId, album.catalogId), ('The Album', 'album-token', '123'));
    expect(asked, ['rthmx.vercel.app']);
  });

  test('a custom Saavn host does not forward searches to the public native mirrors', () async {
    final asked = <String>[];
    final source = SaavnSource(
      host: 'https://private.example/',
      fetch: (uri) async {
        asked.add(uri.host);
        expect(uri.path, '/api/songs');
        throw SourceHttpException(uri, 503);
      },
    );
    await expectLater(source.search('a song'), throwsA(isA<SourceHttpException>()));
    expect(asked, ['private.example']);
  });

  test('an empty Saavn feed also uses the enabled fallback', () async {
    final backup = ListenFreeSource(
      hosts: ['https://listenfree.example/api'],
      fetch: (uri) async => listenFreeResponse({
        'results': uri.queryParameters['query'] == 'trending english'
            ? [{'id': '42', 'name': 'Trending Today'}]
            : [],
      }),
    );
    final primary = SaavnSource(
      fallback: () => backup,
      fetch: (_) async => '{"modules":[]}',
    );
    final shelves = await primary.discover();
    expect(shelves.single.title, 'Trending Now');
    expect(shelves.single.items.single.collectionId, '42');
  });

  test('Saavn song and collection links recover with their Saavn track identities', () async {
    final backup = ListenFreeSource(
      hosts: ['https://listenfree.example/api'],
      fetch: (uri) async {
        switch (uri.path) {
          case '/api/search/songs':
            return listenFreeResponse({'results': [listenFreeSong()]});
          case '/api/search/playlists':
            return listenFreeResponse({'results': [{
              'id': '456',
              'name': 'A Playlist',
              'url': 'https://www.jiosaavn.com/featured/a-playlist/playlist-token',
            }]});
          case '/api/songs':
            expect(uri.queryParameters['link'], endsWith('/song-token'));
            return listenFreeResponse([listenFreeSong()]);
          case '/api/albums':
            expect(uri.queryParameters['link'], endsWith('/album-token'));
            return listenFreeResponse({
              'id': '123',
              'url': 'https://www.jiosaavn.com/album/the-album/album-token',
              'name': 'The Album',
              'songs': [listenFreeSong()],
            });
          case '/api/playlists':
            expect(uri.queryParameters['id'], '456');
            return listenFreeResponse({'id': '456', 'songs': [listenFreeSong()]});
          case '/api/artists/789':
            return listenFreeResponse({'topSongs': [listenFreeSong()], 'topAlbums': [
              {'id': '123', 'name': 'The Album', 'url': 'https://www.jiosaavn.com/album/the-album/album-token'},
            ]});
          default:
            throw StateError('Unexpected ListenFree endpoint');
        }
      },
    );
    final primary = SaavnSource(
      fallback: () => backup,
      fetch: (_) async => throw const SocketException('Saavn down'),
    );
    final opened = await primary.song('song-token');
    final album = await primary.album('album-token');
    final listing = (await primary.searchPlaylists('playlist')).single;
    expect((listing.catalogId, listing.collectionId), ('456', 'playlist-token'));
    final playlist = await primary.expand(listing);
    final searchResult = (await primary.search('Night Drive')).single.track!;
    final artist = await primary.artist(OnlineResult(
      title: 'The Owls', subtitle: '', kind: ResultKind.artist,
      collectionId: 'artist-token', catalogId: '789',
    ));

    for (final track in [opened!, album.single, playlist.single, artist.topSongs.single, searchResult]) {
      expect(track.id, 'saavn:track1');
      expect(track.origin, TrackOrigin.saavn);
      expect(track.uri, 'https://audio.example/recording.m4a');
    }
    expect(album.single.albumId, 'album-token');
    expect(artist.collections.single.collectionId, 'album-token');
    expect(artist.collections.single.catalogId, '123');
  });

  test('playback can resolve the exact Saavn ID without artist metadata', () async {
    final original = Track(
      id: 'saavn:track1', title: 'Night Drive', origin: TrackOrigin.saavn,
      uri: 'https://audio.example/unavailable.m4a',
    );
    final backup = ListenFreeSource(
      hosts: ['https://listenfree.example/api'],
      fetch: (uri) async {
        expect(uri.path, '/api/songs/track1');
        return listenFreeResponse([listenFreeSong(id: 'wrong'), listenFreeSong()]);
      },
    );
    final match = await findReplacement(original, [backup]);
    expect(match?.id, 'listenfree:track1');
    expect(match?.uri, 'https://audio.example/recording.m4a');
    expect(await findReplacement(original, []), isNull);
  });

  test('exact playback recovery goes on after timeouts and a wrong song', () async {
    final original = Track(
      id: 'saavn:track1', title: 'Night Drive', origin: TrackOrigin.saavn,
      uri: 'https://audio.example/unavailable.m4a',
    );
    final asked = <String>[];
    final stalled = Completer<String>();
    final backup = ListenFreeSource(fetch: (uri) async {
      expect(uri.path, '/api/songs/track1');
      asked.add(uri.host);
      return switch (uri.host) {
        'backend2.listenfree.in' || 'backend.listenfree.in' => stalled.future,
        'saavn.bycomsolutions.com' => listenFreeResponse([listenFreeSong(id: 'wrong')]),
        'jiosaavn-api-taupe-phi.vercel.app' => listenFreeResponse([listenFreeSong()]),
        _ => throw StateError('Unexpected host: ${uri.host}'),
      };
    });

    final recovered = await findReplacement(original, [backup]);
    expect(asked, [
      'backend2.listenfree.in', 'backend.listenfree.in', 'saavn.bycomsolutions.com', 'jiosaavn-api-taupe-phi.vercel.app',
    ]);
    expect(recovered?.id, 'listenfree:track1');
    stalled.complete(listenFreeResponse([]));
  });
}
