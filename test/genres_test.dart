import 'dart:convert';
import 'dart:io';

import 'package:arion/core/genres.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/deezer_catalog.dart';
import 'package:arion/services/genre_lookup.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/year_recap.dart';
import 'package:arion/sources/audius.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/soundcloud_web.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Track song(String id, {String title = 'Song', String artist = 'Band', String album = 'Record', List<String> genres = const []}) =>
    Track(id: id, title: title, artist: artist, album: album, origin: TrackOrigin.saavn, uri: 'https://x.invalid/$id', genres: genres);

class _SoundCloudSays extends YtDlp {
  @override
  Future<List<Map<String, dynamic>>> flatSearch(String query, {int? limit}) async => [
    {'id': 1, 'title': 'A', 'uploader': 'U', 'webpage_url': 'https://soundcloud.com/u/a', 'duration': 200, 'genres': ['Electronic', 'Hip Hop'], 'genre': null},
    {'id': 2, 'title': 'B', 'uploader': 'U', 'webpage_url': 'https://soundcloud.com/u/b', 'duration': 200, 'genre': 'Pop'},
    {'id': 3, 'title': 'C', 'uploader': 'U', 'webpage_url': 'https://soundcloud.com/u/c', 'duration': 200},
  ];
}

void main() {
  test('SoundCloud songs keep the genres it lists', () async {
    final found = await SoundCloudSource(_SoundCloudSays(), web: SoundCloudWeb(get: (_) async => throw Exception('down'))).search('x');
    expect([for (final r in found) r.track!.genres], [['Electronic', 'Hip-Hop/Rap'], ['Pop'], <String>[]]);
  });

  test('genre names from every service come out as one spelling', () {
    expect(cleanGenre('Rap/Hip Hop'), 'Hip-Hop/Rap');
    expect(cleanGenre('hip hop'), 'Hip-Hop/Rap');
    expect(cleanGenre('Hip-Hop/Rap'), 'Hip-Hop/Rap');
    expect(cleanGenre('R&B/Soul'), 'R&B');
    expect(cleanGenre('Electro'), 'Electronic');
    expect(cleanGenre('Films/Games'), 'Soundtrack');
    expect(cleanGenre('drum and bass'), 'Drum And Bass');
    expect(cleanGenre('IDM'), 'IDM');
    expect(cleanGenre('ELECTRONIC'), 'Electronic');
    for (final nothing in ['', ' ', 'Other', 'Unknown', '(13)', '13', 'Music', 'Podcast', 'x' * 60]) {
      expect(cleanGenre(nothing), isNull, reason: nothing);
    }
    expect(cleanGenres(['Pop; Rock', 'pop', null, 'Other', 'Jazz', 'Blues'], max: 3), ['Pop', 'Rock', 'Jazz']);
  });

  test('a track keeps its genres, cleaned, through storage', () {
    final t = song('a', genres: const ['Pop', 'Rock']);
    expect(Track.fromJson(t.toJson()).genres, ['Pop', 'Rock']);
    expect(song('b').toJson().containsKey('genres'), isFalse);
    expect(Track.fromJson({...song('c').toJson(), 'genres': ['rap', 'Other', 7, 'Pop', 'Jazz', 'Blues', 'Soul', 'Folk']}).genres, ['Hip-Hop/Rap', 'Pop', 'Jazz', 'Blues', 'Soul', 'Folk']);
    expect(t.copyWith(title: 'New').genres, ['Pop', 'Rock']);
    expect(t.copyWith(genres: const ['Jazz']).genres, ['Jazz']);
  });

  test('only the first few genres count, as many as you chose', () async {
    addTearDown(() => GenreLookup.limit = GenreLookup.defaultLimit);
    final t = song('many', genres: const ['A', 'B', 'C', 'D', 'E']);
    expect(GenreLookup.limit, 3);
    expect(GenreLookup.genresOf(t), ['A', 'B', 'C']);
    GenreLookup.limit = 5;
    expect(GenreLookup.genresOf(t), ['A', 'B', 'C', 'D', 'E']);
    GenreLookup.limit = 1;
    expect(GenreLookup.genresOf(t), ['A']);
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect(settings.genreLimit, 3);
    settings.genreLimit = 99;
    expect(settings.genreLimit, storedGenres);
    settings.genreLimit = 0;
    expect(settings.genreLimit, 1);
  });

  test('Audius says the genre', () {
    final t = AudiusSource.track({'id': '1', 'title': 'T', 'genre': 'Electronic', 'user': {'name': 'A'}});
    expect(t?.genres, ['Electronic']);
  });

  test('Musify’s page names the genres of its own song, not the ones listed beside it', () {
    const page = '<html><body><a class="chip-genre">Metal</a>'
        '<script type="application/ld+json">{"@type":"MusicRecording","genre":["R\\u0027n\\u0027B","Pop"]}</script></body></html>';
    expect(MusifySource.parseGenres(page), ["R'n'B", 'Pop']);
    const facts = '<div class="track-facts__item--genres"><a class="chip-genre">Rock</a></div><a class="chip-genre">Metal</a>';
    expect(MusifySource.parseGenres(facts), ['Rock']);
    expect(MusifySource.parseGenres('<html></html>'), isEmpty);
  });

  test('a Musify song gets its genre from its own page first', () async {
    final dir = Directory.systemTemp.createTempSync('arion_genres_musify');
    addTearDown(() => dir.deleteSync(recursive: true));
    final asked = <String>[];
    Future<String> get(Uri uri) async {
      asked.add(uri.host);
      if (uri.host == 'musify.club') {
        return '<script type="application/ld+json">{"genre":["Pop","Christmas"]}</script>';
      }
      throw StateError(uri.toString());
    }

    final lookup = GenreLookup(File(p.join(dir.path, 'genres.json')), deezer: DeezerCatalog(get: get), get: get, spacing: Duration.zero);
    final t = Track(
      id: 'musify:1', title: 'Winter Song', artist: 'Someone', origin: TrackOrigin.musify,
      uri: 'musify:1', pageUrl: 'https://musify.club/track/someone-winter-song-1',
    );
    lookup.want([t]);
    await lookup.idle;
    expect(lookup.of(t), ['Pop', 'Christmas']);
    expect(asked, ['musify.club']);
  });

  group('looking up the rest', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('arion_genres'));
    tearDown(() => dir.deleteSync(recursive: true));

    final asked = <String>[];
    Future<String> get(Uri uri) async {
      asked.add('${uri.host}${uri.path}');
      if (uri.host == 'api.deezer.com' && uri.path == '/search') {
        final q = uri.queryParameters['q']!;
        return jsonEncode({
          'data': [
            if (q.contains('Dua Lipa') || q.contains('Daft Punk'))
              {
                'title': q.contains('Dua') ? 'Levitating' : 'One More Time',
                'duration': 200,
                'artist': {'name': q.contains('Dua') ? 'Dua Lipa' : 'Daft Punk'},
                'album': {'id': q.contains('Dua') ? 1 : 2, 'title': q.contains('Dua') ? 'Future Nostalgia' : 'Discovery', 'cover_xl': 'https://c/x.jpg'},
              },
          ],
        });
      }
      if (uri.host == 'api.deezer.com' && uri.path.startsWith('/album/')) {
        return jsonEncode({
          'genres': {'data': [uri.path.endsWith('/1') ? {'name': 'Pop'} : {'name': 'Electro'}]},
        });
      }
      if (uri.host == 'itunes.apple.com') {
        return jsonEncode({
          'results': [
            {'trackName': 'Hello', 'artistName': 'Adele', 'primaryGenreName': 'Pop'},
            {'trackName': 'Other', 'artistName': 'Someone', 'primaryGenreName': 'Jazz'},
          ],
        });
      }
      throw StateError(uri.toString());
    }

    GenreLookup make() => GenreLookup(File(p.join(dir.path, 'genres.json')), deezer: DeezerCatalog(get: get), get: get, spacing: Duration.zero);

    test('Deezer’s album genre first, then Apple’s, and every answer is kept', () async {
      asked.clear();
      final lookup = make();
      final levitating = song('1', title: 'Levitating', artist: 'Dua Lipa', album: 'Future Nostalgia');
      final hello = song('2', title: 'Hello', artist: 'Adele', album: '25');
      final nobody = song('3', title: 'Nothing', artist: 'Nobody', album: 'Nope');
      final own = song('4', title: 'Mine', artist: 'Me', genres: const ['Jazz']);
      lookup.want([levitating, hello, nobody, own]);
      expect(lookup.pending, greaterThan(0));
      await lookup.idle;
      expect(lookup.of(levitating), ['Pop']);
      expect(lookup.of(hello), ['Pop']);
      expect(lookup.of(nobody), isEmpty);
      // A song's own genres are never looked up or replaced.
      expect(lookup.of(own), ['Jazz']);
      expect(asked.any((a) => a.contains('Mine')), isFalse);

      // Remembered across launches, nothing asked again.
      final count = asked.length;
      final again = make();
      await again.load();
      expect(again.of(levitating), ['Pop']);
      again.want([levitating, hello, nobody]);
      await again.idle;
      expect(asked.length, count);
    });

    test('ensure looks a song up right away, once, and keeps the answer', () async {
      asked.clear();
      final lookup = make();
      final levitating = song('1', title: 'Levitating', artist: 'Dua Lipa', album: 'Future Nostalgia');
      expect(await lookup.ensure(levitating), ['Pop']);
      final count = asked.length;
      expect(count, greaterThan(0));
      expect(await lookup.ensure(levitating), ['Pop']);
      expect(asked.length, count);
      // Its own genres are used as they are, nothing asked.
      expect(await lookup.ensure(song('4', title: 'Mine', artist: 'Me', genres: const ['Jazz'])), ['Jazz']);
      expect(asked.length, count);
      lookup.enabled = false;
      expect(await lookup.ensure(song('5', title: 'Other', artist: 'Someone')), isEmpty);
      await lookup.idle;
    });

    test('a song nobody knows is asked about again after a few days', () async {
      var now = DateTime(2026, 12, 1);
      final lookup = GenreLookup(File(p.join(dir.path, 'g2.json')), deezer: DeezerCatalog(get: get), get: get, spacing: Duration.zero, now: () => now);
      final nobody = song('3', title: 'Nothing', artist: 'Nobody', album: 'Nope');
      lookup.want([nobody]);
      await lookup.idle;
      asked.clear();
      final soon = GenreLookup(File(p.join(dir.path, 'g2.json')), deezer: DeezerCatalog(get: get), get: get, spacing: Duration.zero, now: () => now.add(const Duration(days: 1)));
      await soon.load();
      soon.want([nobody]);
      await soon.idle;
      expect(asked, isEmpty);
      final later = GenreLookup(File(p.join(dir.path, 'g2.json')), deezer: DeezerCatalog(get: get), get: get, spacing: Duration.zero, now: () => now.add(const Duration(days: 4)));
      await later.load();
      later.want([nobody]);
      await later.idle;
      expect(asked, isNotEmpty);
    });

    test('only songs never asked about count as news', () async {
      var now = DateTime(2026, 12, 1);
      GenreLookup at() => GenreLookup(File(p.join(dir.path, 'g4.json')), deezer: DeezerCatalog(get: get), get: get, spacing: Duration.zero, now: () => now);
      final nobody = song('3', title: 'Nothing', artist: 'Nobody', album: 'Nope');
      final first = at();
      first.want([nobody]);
      expect(first.firstTime, 1);
      await first.idle;
      expect(first.firstTime, 0);
      now = now.add(const Duration(days: 4));
      final again = at();
      await again.load();
      again.want([nobody]);
      expect(again.pending, greaterThan(0));
      expect(again.firstTime, 0);
      await again.idle;
    });

    test('a failed lookup is not remembered', () async {
      var down = true;
      Future<String> flaky(Uri uri) async => down ? throw const SocketException('offline') : get(uri);
      final lookup = GenreLookup(File(p.join(dir.path, 'g3.json')), deezer: DeezerCatalog(get: flaky), get: flaky, spacing: Duration.zero);
      final hello = song('2', title: 'Hello', artist: 'Adele', album: '25');
      lookup.want([hello]);
      await lookup.idle;
      expect(lookup.of(hello), isEmpty);
      down = false;
      lookup.want([hello]);
      await lookup.idle;
      expect(lookup.of(hello), ['Pop']);
    });

    test('your library by genre', () async {
      final lookup = make();
      GenreLookup.shared = lookup;
      addTearDown(() => GenreLookup.shared = null);
      final songs = [
        song('1', title: 'Levitating', artist: 'Dua Lipa', album: 'Future Nostalgia'),
        song('2', title: 'Hello', artist: 'Adele'),
        song('3', title: 'Both', genres: const ['Pop', 'Rock']),
        song('4', title: 'Alone', genres: const ['Rock']),
        song('5', title: 'Nothing', artist: 'Nobody'),
      ];
      File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
        'tracks': {for (final s in songs) s.id: s.toJson()},
        'liked': {for (final s in songs) s.id: 1},
      }));
      final library = LibraryService(await UserLibrary.load(directory: dir));
      var told = 0;
      library.addListener(() => told++);
      lookup.addListener(library.genresChanged);
      // Before any lookup: only what the songs say themselves.
      expect([for (final g in library.genres) (g.name, g.tracks.length)], [('Rock', 2), ('Pop', 1)]);
      lookup.want(library.tracks);
      await lookup.idle;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(told, greaterThan(0));
      expect([for (final g in library.genres) (g.name, g.tracks.length)], [('Pop', 3), ('Rock', 2)]);
      expect(library.genres.expand((g) => g.tracks).any((t) => t.id == '5'), isFalse);
    });
  });

  test('the recap names the genres you played most', () {
    final tracks = {
      for (var i = 0; i < 6; i++) 'a$i': song('a$i', genres: const ['Pop']),
      'b': song('b', genres: const ['Rock', 'Pop']),
      'c': song('c'),
      'd': song('d'),
    };
    final plays = <(String, int)>[];
    var at = DateTime(2026, 3, 1).millisecondsSinceEpoch;
    void play(String id, int times) {
      for (var i = 0; i < times; i++) {
        plays.add((id, at += 60000));
      }
    }

    for (var i = 0; i < 6; i++) {
      play('a$i', 1);
    }
    play('b', 3);
    play('c', 5);
    play('d', 1);
    final r = YearRecap.of(2026, plays, tracks)!;
    // Every genre of a song counts, and unknown ones don't.
    expect(r.topGenres, [(name: 'Pop', plays: 9), (name: 'Rock', plays: 3)]);
    expect(r.genrePlays, 9);
    expect(r.plays, 15);
    // The top genre's songs include one that only lists it second.
    expect([for (final t in r.genreSongs) t.id], contains('b'));
    expect([for (final t in r.needGenres) t.id], ['c', 'd']);
    final looked = YearRecap.of(2026, plays, tracks, genreOf: (t) => t.id == 'c' ? ['Jazz'] : t.genres)!;
    expect(looked.topGenres.take(2), [(name: 'Pop', plays: 9), (name: 'Jazz', plays: 5)]);
  });

  test('genres are read from a file’s tags', () async {
    final dir = Directory.systemTemp.createTempSync('arion_tagged');
    addTearDown(() => dir.deleteSync(recursive: true));
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    final tags = readAllMetadata(file, getImage: false) as Mp3Metadata;
    tags
      ..setTitle('Tagged')
      ..setArtist('Someone')
      ..setGenres(['Hip Hop', 'Other']);
    Id3v4Writer().write(file, tags);
    final user = await UserLibrary.load(directory: dir);
    final track = await LibraryService(user).readOpenedFile(file.path);
    expect(track?.genres, ['Hip-Hop/Rap']);
  });
}
