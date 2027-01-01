import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/game_songs.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/zophar.dart';
import 'package:arion/ui/tabs/search_tab.dart';
import 'package:arion/ui/widgets/khinsider_songs_tile.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const site = 'https://downloads.khinsider.com/game-soundtracks/album';

String songPage(String name, {bool flac = true, String album = 'Lantern Quest', String? title}) => '''
  <a href="/game-soundtracks/album/lantern-quest">back</a>
  <div id="pageContent">
    <span class="song-metadata">Album name: <b>$album</b><br>Song name: <b>${title ?? name}</b></span>
    <a href="$site/lantern-quest/other.mp3">next song</a>
    <a href="https://files.invalid/$name.mp3">MP3</a>
    ${flac ? '<a href="https://files.invalid/$name.flac">FLAC</a>' : ''}
  </div>''';

Track song(String page) => Track(id: 'khinsider:$page', title: 'A', origin: TrackOrigin.khinsider, uri: 'khinsider:$page');

final list = gzip.encode(utf8.encode([
  'lantern-quest\t1\t7\tHarbour Lights',
  'lantern-quest\t2\t7\tHarbour Lights (Night)',
  'lantern-quest\t\t9\tDIRE Cavern',
  'lantern-quest-piano\t\t1\tHarbour Lights',
  'unlisted-game-2001\t\t3\tÉtude de Harbour',
  'broken line',
].join('\n')));
final albums = gzip.encode(utf8.encode(jsonEncode({
  'coverage': {'albums': 2},
  'albums': [
    {'slug': 'lantern-quest', 'title': 'Lantern Quest {"Deluxe"}', 'year': 1998, 'album_type': 'Gamerip', 'platforms': ['N64'], 'publishers': ['Lampworks'], 'cover': 'https://files.invalid/soundtracks/lantern-quest/Front.jpg'},
    {'slug': 'lantern-quest-piano', 'title': 'Lantern Quest on Piano', 'year': null, 'album_type': 'Arrangement', 'platforms': [], 'publishers': [], 'cover': null},
  ],
})));

Future<http.StreamedResponse> Function(http.BaseRequest) server({String? sum, List<String>? asked}) => (request) async {
  asked?.add(request.url.pathSegments.last);
  final body = switch (request.url.pathSegments.last) {
    'songs-index.json' => utf8.encode(jsonEncode({'sha256': sum ?? '${sha256.convert(list)}', 'generated': '2026-12-27T15:42:54Z'})),
    'songs.tsv.gz' => list,
    _ => albums,
  };
  // In small pieces, so names and brackets fall across them.
  return http.StreamedResponse(Stream.fromIterable([for (var i = 0; i < body.length; i += 7) body.sublist(i, i + 7 > body.length ? body.length : i + 7)]), 200);
};

class _Idle extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;
  @override
  bool get playing => false;
  @override
  bool get offlineMode => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('arion-game-songs'));
  tearDown(() => folder.deleteSync(recursive: true));

  group('a KHInsider song’s files', () {
    test('come from its own page, without the mirror', () async {
      for (final flac in [false, true]) {
        final source = KhinsiderSource(
          preferFlac: () => flac,
          fetch: (_) async => fail('asked the mirror'),
          fetchPage: (uri) async => songPage('theme'),
        );
        expect((await source.stream(song('$site/lantern-quest/theme.mp3'))).url, 'https://files.invalid/theme.${flac ? 'flac' : 'mp3'}');
      }
      final only = KhinsiderSource(preferFlac: () => true, fetch: (_) async => fail('asked the mirror'), fetchPage: (_) async => songPage('theme', flac: false));
      expect((await only.stream(song('$site/lantern-quest/theme.mp3'))).url, 'https://files.invalid/theme.mp3');
    });

    test('come from the mirror when the page is closed, gone or says Error', () async {
      for (final page in <Future<String?> Function(Uri)>[
        (_) async => throw const SocketException('x'),
        (_) async => null,
        (_) async => '<div id="pageContent"><h2>Error</h2></div>',
      ]) {
        final source = KhinsiderSource(fetch: (_) async => '{"mp3":"https://files.invalid/mirror.mp3"}', fetchPage: page);
        expect((await source.stream(song('$site/lantern-quest/theme.mp3'))).url, 'https://files.invalid/mirror.mp3');
      }
    });
  });

  test('a pasted song opens from its own page when the mirror fails or is slow', () async {
    for (final mirror in <Future<String> Function(Uri)>[
      (_) async => throw Exception('overloaded'),
      (_) => Future.delayed(const Duration(milliseconds: 300), () => throw Exception('late')),
    ]) {
      final source = KhinsiderSource(fetch: mirror, fetchPage: (_) async => songPage('theme', title: 'Main &amp; Theme'), tagsOf: (uri) async => throw SocketException('$uri'))..patience = const Duration(milliseconds: 50);
      final t = (await source.song('$site/lantern-quest/theme.mp3'))!;
      expect([t.title, t.album, t.albumId, t.uri], ['Main & Theme', 'Lantern Quest', '$site/lantern-quest', 'khinsider:$site/lantern-quest/theme.mp3']);
    }
    // The file itself says more than its page.
    final tagged = KhinsiderSource(
      fetch: (_) async => throw Exception('overloaded'),
      fetchPage: (_) async => songPage('theme'),
      tagsOf: (uri) async => '$uri' == 'https://files.invalid/theme.mp3'
          ? (title: 'Tag title', artist: 'Mara Quill', album: 'Tag album', year: 1998, trackNumber: 4, cover: Uint8List.fromList([1, 2]), duration: const Duration(seconds: 90))
          : null,
    )..patience = const Duration(milliseconds: 50);
    final full = (await tagged.song('$site/lantern-quest/theme.mp3'))!;
    // Named as the site names it, so it is the same song as in its album.
    expect([full.title, full.album, full.artist, full.year, full.trackNumber, full.duration, full.artBytes], ['theme', 'Lantern Quest', 'Mara Quill', 1998, 4, const Duration(seconds: 90), [1, 2]]);
    final neither = KhinsiderSource(fetch: (_) async => throw Exception('overloaded'), fetchPage: (_) async => null)..patience = const Duration(milliseconds: 50);
    await expectLater(neither.song('$site/lantern-quest/theme.mp3'), throwsA(isA<Exception>()));
  });

  test('what a song opened without the mirror lacks is filled in once its album can be read', () async {
    final user = await UserLibrary.load(directory: folder);
    var up = false, asked = 0;
    final source = KhinsiderSource(
      fetch: (_) async {
        asked++;
        if (!up) throw Exception('overloaded');
        return jsonEncode({'name': 'Lantern Quest', 'albumArtist': 'Mara Quill', 'year': '1998', 'coverUrl': 'https://files.invalid/front.jpg', 'platforms': ['N64'], 'tracks': [
          {'title': 'Theme (album)', 'number': 4, 'duration': '1:30', 'url': '$site/lantern-quest/theme.mp3'},
          {'title': 'Other', 'number': 5, 'url': '$site/lantern-quest/other.mp3'},
        ]});
      },
      fetchPage: (_) async => songPage('theme'),
      tagsOf: (_) async => null,
    )..patience = const Duration(milliseconds: 50);
    source.onRead = (songs) => user.fillIn(songs, KhinsiderSource.filled);
    final t = (await source.song('$site/lantern-quest/theme.mp3'))!;
    expect(KhinsiderSource.lacksDetails(t), isTrue);
    user.toggleLike(t);
    asked = 0;
    await source.completeLater(t);
    // Not again at once: a mirror that is away isn't asked at every song.
    await source.completeLater(t);
    expect(asked, 1);
    expect(user.stored(t.id)!.rawArtist, 'Unknown artist');
    up = true;
    await source.album('$site/lantern-quest');
    final now = user.stored(t.id)!;
    expect([now.id, now.rawTitle, now.rawArtist, now.album, now.artUrl, now.year, now.trackNumber, now.duration, now.consoles],
        [t.id, 'theme', 'Mara Quill', 'Lantern Quest', 'https://files.invalid/front.jpg', 1998, 4, const Duration(seconds: 90), 'N64']);
    // An artist it has, from its file or from you, stays.
    expect(KhinsiderSource.filled(t.copyWith(artist: 'Yours'), now).rawArtist, 'Yours');
    asked = 0;
    await source.completeLater(t);
    expect(asked, 0);
    await user.flushed();
  });

  test('the downloaded list finds songs by title and by game, and is there after a restart', () async {
    final asked = <String>[];
    final songs = KhinsiderSongs(folder, send: server(asked: asked));
    expect(songs.ready, isFalse);
    expect(await songs.search('harbour'), isEmpty);
    await songs.download();
    expect(songs.error, isNull);
    expect(songs.songs, 5);
    expect(asked, ['songs-index.json', 'songs.tsv.gz', 'library.json.gz']);
    expect([for (final f in folder.listSync()) f.uri.pathSegments.last]..sort(), ['about.json', 'songs.gz']);

    final again = KhinsiderSongs(folder);
    expect(again.from, DateTime.utc(2026, 12, 27, 15, 42, 54));
    final found = await again.search('harbour LIGHTS');
    // The game's own before a piano version of it.
    expect([for (final t in found) (t.title, t.album)], [
      ('Harbour Lights', 'Lantern Quest {"Deluxe"}'),
      ('Harbour Lights', 'Lantern Quest on Piano'),
      ('Harbour Lights (Night)', 'Lantern Quest {"Deluxe"}'),
    ]);
    expect(found.first.artist, 'Lampworks');
    expect(found.first.year, 1998);
    expect(found.first.consoles, 'N64');
    expect(found.first.discNumber, 1);
    expect(found.first.artUrl, 'https://files.invalid/soundtracks/lantern-quest/thumbs_large/Front.jpg');
    expect([for (final t in await again.search('lantern dire')) t.title], ['DIRE Cavern']);
    expect([for (final t in await again.search('étude')) t.album], ['Unlisted Game 2001']);
    // An album's name alone is what the album search is for.
    expect(await again.search('lantern quest'), isEmpty);
    expect(await again.search('a'), isEmpty);

    await again.remove();
    expect(again.ready, isFalse);
    expect(await again.search('harbour'), isEmpty);
    expect(KhinsiderSongs(folder).ready, isFalse);
  });

  test('a list that arrives wrong, or not on this network, leaves the old one', () async {
    await KhinsiderSongs(folder, send: server()).download();
    final songs = KhinsiderSongs(folder, send: server(sum: 'other'));
    await songs.download();
    expect(songs.error, contains('changed'));
    expect(await songs.search('harbour'), isNotEmpty);
    final metered = KhinsiderSongs(folder, send: (_) async => fail('used mobile data'), allowed: () async => false);
    await metered.download();
    expect(metered.error, contains('Wi-Fi'));
    expect(metered.ready, isTrue);
    late KhinsiderSongs stopped;
    stopped = KhinsiderSongs(folder, send: (request) {
      if (request.url.path.endsWith('library.json.gz')) stopped.cancel();
      return server()(request);
    });
    await stopped.download();
    expect([stopped.error, stopped.progress, stopped.ready], [null, null, true]);
    expect(Directory('${folder.path}/new').existsSync(), isFalse);
  });

  group('a song from the list', () {
    final listed = KhinsiderSongs.trackOf((slug: 'lantern-quest', disc: 2, number: 7, title: 'Up/Down 50%', album: 'Lantern Quest', year: null, cover: null, consoles: const [], type: 'Soundtrack', publisher: null));

    test('can be saved, shared and passed on like any other', () {
      expect(trackFromExternalJson(listed.toPortableJson())?.uri, listed.uri);
      final link = MusicLink.parse(listed.pageUrl!)!;
      // The very song, not its album.
      expect((link.kind, link.id), (LinkKind.song, listed.pageUrl!));
    });

    test('is found again from the link to it, before it was ever played', () async {
      final source = KhinsiderSource(
        fetch: (uri) async => jsonEncode({'name': 'Lantern Quest', 'tracks': [
          {'title': 'Up/Down 50%', 'number': 7, 'url': '$site/lantern-quest/right.mp3'},
        ]}),
        fetchPage: (_) async => throw const SocketException('challenge'),
      );
      expect((await source.song(MusicLink.parse(listed.pageUrl!)!.id))?.pageUrl, '$site/lantern-quest/right.mp3');
    });

    test('plays from the page its name leads to, looked for only once', () async {
      final asked = <String>[];
      final source = KhinsiderSource(
        fetch: (_) async => fail('asked the mirror'),
        fetchPage: (uri) async {
          asked.add('$uri');
          return '$uri'.endsWith('/07%2520Up%252FDown%252050%2525.mp3') ? songPage('found') : null;
        },
      );
      expect((await source.stream(listed)).url, 'https://files.invalid/found.mp3');
      expect(asked.first, '$site/lantern-quest/2-07.%2520Up%252FDown%252050%2525.mp3');
      asked.clear();
      await source.stream(listed);
      expect(asked, hasLength(1));
    });

    test('is looked up in its album when no name fits, and only the site’s refusal ends the guessing', () async {
      var pages = 0;
      final source = KhinsiderSource(
        fetch: (uri) async => uri.path == '/api/album'
            ? jsonEncode({'name': 'Lantern Quest', 'tracks': [
                {'title': 'Up/Down 50%', 'number': 3, 'url': '$site/lantern-quest/wrong.mp3'},
                {'title': 'up/down 50%', 'number': 7, 'url': '$site/lantern-quest/right.mp3'},
              ]})
            : jsonEncode({'mp3': 'https://files.invalid/${uri.queryParameters['url']!.split('/').last}'}),
        fetchPage: (_) async {
          pages++;
          throw const SocketException('challenge');
        },
      );
      expect((await source.stream(listed)).url, 'https://files.invalid/right.mp3');
      expect(pages, 2);
    });
  });

  group('games read before', () {
    test('have their songs found by title, each source its own', () async {
      final read = ReadGames(folder);
      final khinsider = KhinsiderSource(
        read: read,
        fetch: (_) async => jsonEncode({'name': 'Lantern Quest', 'tracks': [{'title': 'Harbour Lights', 'number': 1, 'url': '$site/lantern-quest/1.mp3'}]}),
      );
      ZopharSource zophar({required bool flac}) => ZopharSource(read: read, preferFlac: () => flac, fetch: (_) async => '''
        <div id="music_info"><h2>Some Game</h2></div>
        <table id="tracklist"><tr class="trackrow"><td class="name">Harbour Theme</td>
          <td class="download"><a href="https://fi.zophar.net/soundfiles/nintendo-64-usf/some-game/02%20A.mp3">MP3</a>
          <a href="https://fi.zophar.net/soundfiles/nintendo-64-usf/some-game/02%20A.flac">FLAC</a></td></tr></table>''');
      expect(await khinsider.search('harbour'), isEmpty);
      final songs = await khinsider.album('$site/lantern-quest');
      await zophar(flac: true).album('https://www.zophar.net/music/nintendo-64-usf/some-game');
      final found = await khinsider.search('harbour');
      expect([for (final r in found) r.track!.uri], [songs.single.uri]);
      expect(found.single.kind, ResultKind.track);
      expect((await zophar(flac: true).search('some harbour')).single.track!.uri, endsWith('02%20A.flac'));
      // Read as FLAC, wanted as MP3 since.
      final mp3 = (await zophar(flac: false).search('harbour')).single.track!;
      expect([mp3.uri, mp3.downloadExtension], [endsWith('02%20A.mp3'), 'mp3']);
    });

    test('make room for new ones, the oldest first', () async {
      final read = ReadGames(folder, keep: 2);
      Track of(String name) => Track(id: 'zophar:$name', title: 'Theme $name', origin: TrackOrigin.zophar, uri: 'https://fi.zophar.net/$name.mp3');
      for (final (i, name) in ['one', 'two', 'three'].indexed) {
        await read.note(name, [of(name)]);
        for (final f in folder.listSync().whereType<File>()) {
          if (f.readAsStringSync().contains('Theme $name')) f.setLastModifiedSync(DateTime(2026, 1, i + 1));
        }
      }
      expect({for (final t in await read.search(TrackOrigin.zophar, 'theme')) t.title}, {'Theme two', 'Theme three'});
    });

    test('stand for the same song in the list', () async {
      final songs = KhinsiderSongs(Directory('${folder.path}/list'), send: server());
      await songs.download();
      final source = KhinsiderSource(
        songs: songs,
        read: ReadGames(Directory('${folder.path}/read')),
        fetch: (_) async => jsonEncode({'name': 'Lantern Quest', 'tracks': [{'title': 'Dire Cavern', 'number': 9, 'url': '$site/lantern-quest/9.mp3'}]}),
      );
      await source.album('$site/lantern-quest');
      expect([for (final r in await source.search('cavern')) r.track!.uri], ['khinsider:$site/lantern-quest/9.mp3']);
    });
  });

  for (final (chips, chip) in [('sources', 'KHInsider'), ('groups', 'Game OSTs')]) {
  testWidgets('$chip results offer the list, and show songs once it is there', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final user = (await tester.runAsync(() => UserLibrary.load(directory: Directory('${folder.path}/user')..createSync())))!;
    final library = LibraryService(user);
    addTearDown(library.dispose);
    // Outside the test's own clock, where files are really read.
    final songs = (await tester.runAsync(() async => KhinsiderSongs(Directory('${folder.path}/list'), send: server())))!;
    final source = KhinsiderSource(songs: songs, fetch: (_) async => '{"items":[]}', fetchPage: (_) async => null);
    SharedPreferences.setMockInitialValues({'searchChips': chips, 'podcasts': false, 'smartPlaylists': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: library),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: songs),
        ChangeNotifierProvider<PlayerService>.value(value: _Idle()),
        ChangeNotifierProvider.value(value: DownloadService(StreamResolver(MusifySource(), YtDlp(), source))),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchTab(initialQuery: 'cavern'))),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(KhinsiderSongsTile), findsNothing, reason: 'only under its own chip');
    await tester.ensureVisible(find.text(chip));
    await tester.tap(find.text(chip));
    await tester.pumpAndSettle();
    expect(find.byType(KhinsiderSongsTile), findsOneWidget);
    expect(find.textContaining('41 MB'), findsOneWidget);
    await tester.runAsync(songs.download);
    for (var i = 0; i < 20 && find.textContaining('DIRE Cavern').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('DIRE Cavern', findRichText: true), findsWidgets);
    expect(find.byType(KhinsiderSongsTile), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  }
}
