// Regressions for the whole-codebase audit of 43ed617.
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/album_match.dart';
import 'package:arion/services/flac_first.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/next_preload.dart';
import 'package:arion/services/pairing.dart';
import 'package:arion/services/playlist_import.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'jam_test.dart' show AnySource, FakePlayer, song;

Track _made(String title, {bool explicit = false, Duration? duration}) =>
    Track(id: 'saavn:$title$explicit', title: title, artist: 'Band', origin: TrackOrigin.saavn, explicit: explicit, duration: duration, uri: 'https://a.invalid/$title');

/// A guest that speaks to the host directly.
class _Raw {
  _Raw(this.socket) {
    socket.listen((data) => got.add(jsonDecode(data as String) as Map), onError: (_) {}, onDone: () {});
  }

  static Future<_Raw> open(JamService host) async {
    final a = decodeJamCode(host.code!)!;
    return _Raw(await WebSocket.connect('ws://127.0.0.1:${a.port}/jam?k=${a.token}'));
  }

  final WebSocket socket;
  final got = <Map>[];
  void send(Map<String, Object> m) => socket.add(jsonEncode(m));
  List<Map> get found => [for (final m in got) if (m['t'] == 'found') m];
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(done(), isTrue);
}

void main() {
  test('both sides of a pairing get the same key only with the same code, unaltered', () {
    final who = <Object>['a', 'b'];
    final typed = Pairing(1234, typing: true), shown = Pairing(1234, typing: false);
    expect(typed.key(shown.public, who), shown.key(typed.public, who));
    final wrong = Pairing(1235, typing: false);
    expect(typed.key(wrong.public, who), isNot(wrong.key(typed.public, who)));
    // Someone in between answering for either side, or changing who is who.
    final other = Pairing(1, typing: false);
    expect(typed.key(other.public, who), isNot(shown.key(typed.public, who)));
    expect(typed.key(shown.public, ['a', 'c']), isNot(shown.key(typed.public, who)));
  });

  Future<(FakePlayer, JamService)> host({List<OnlineSource> sources = const []}) async {
    final player = FakePlayer();
    final jam = JamService(player, sources, findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    addTearDown(jam.stop);
    expect(await jam.startHosting(), isNull);
    await player.playQueue([song('One')]);
    return (player, jam);
  }

  test('one request puts one song into the Jam, and a bad one is answered', () async {
    final (player, jam) = await host(sources: [AnySource([song('Xylophone', artist: 'Band')])]);
    final guest = await _Raw.open(jam);
    addTearDown(guest.socket.close);
    guest.send({'t': 'hello', 'name': 'A'});
    for (var id = 1; id <= 2; id++) {
      guest.send({'t': 'find', 'id': id, 'title': 'Xylophone', 'artist': 'Band', 'op': 'op1'});
      await _until(() => guest.found.length == id);
    }
    expect([for (final m in guest.found) m['ok']], [true, true]);
    expect(player.upNext.length, 1);
    guest.send({'t': 'find', 'id': 3, 'title': '', 'artist': ''});
    await _until(() => guest.found.length == 3);
    expect(guest.found.last['ok'], isFalse);
  });

  test('guests let in together don’t exceed the Jam', () async {
    final (_, jam) = await host();
    final raw = <_Raw>[];
    addTearDown(() async {
      for (final g in raw) {
        await g.socket.close();
      }
    });
    for (var i = 0; i < JamService.maxGuests - 1; i++) {
      raw.add(await _Raw.open(jam));
      raw.last.send({'t': 'hello', 'name': '$i'});
    }
    await _until(() => jam.guests.length == JamService.maxGuests - 1);
    final late = [await _Raw.open(jam), await _Raw.open(jam)];
    raw.addAll(late);
    for (final g in late) {
      g.send({'t': 'hello', 'name': 'late'});
    }
    await _until(() => jam.guests.length == JamService.maxGuests);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(jam.guests.length, JamService.maxGuests);
  });

  test('a public name that leads into the home network is not played', () async {
    final (player, jam) = await host();
    jam.sourceOn = (_) => true;
    jam.lookUp = (name) async => [InternetAddress('192.168.1.1')];
    final guest = await _Raw.open(jam);
    addTearDown(guest.socket.close);
    guest.send({'t': 'hello', 'name': 'A'});
    final track = Track(id: 'link:x', title: 'Home', artist: 'Band', origin: TrackOrigin.link, uri: 'https://router.example.com/a.mp3');
    guest.send({'t': 'find', 'id': 1, 'title': 'Home', 'artist': 'Band', 'track': track.toPortableJson()});
    await _until(() => guest.found.isNotEmpty);
    expect(guest.found.single['ok'], isFalse);
    expect(player.upNext, isEmpty);
  });

  test('an explicit song is not swapped for its clean edit', () {
    const long = Duration(minutes: 3);
    final wanted = _made('Words', explicit: true, duration: long);
    expect(FlacFirst.sameRecording(wanted, [_made('Words', duration: long)]), isNull);
    expect(FlacFirst.sameRecording(wanted, [_made('Words', explicit: true, duration: long)]), isNotNull);
  });

  test('an album of the same name with other songs is not the album', () async {
    const wanted = ImportedList('Same Name', [ImportedSong('Alpha', 'Band'), ImportedSong('Bravo', 'Band'), ImportedSong('Charlie', 'Band')]);
    final other = _Albums([_made('Xray'), _made('Yankee'), _made('Zulu')]);
    expect(await findAlbumResult(wanted, [other]), isNull);
    final right = _Albums([_made('Alpha'), _made('Bravo (Remastered)'), _made('Zulu')]);
    expect(await findAlbumResult(wanted, [right]), isNotNull);
  });

  test('a link to a KHInsider song of the list opens the song, not the album', () {
    const album = 'https://downloads.khinsider.com/game-soundtracks/album/some-game';
    final link = MusicLink.parse('$album#1-2-A%20Song')!;
    expect((link.kind, link.id), (LinkKind.song, '$album#1-2-A%20Song'));
    expect(MusicLink.parse(album)!.kind, LinkKind.album);
  });

  test('asking for better lyrics never loses the timed ones saved', () async {
    final dir = await Directory.systemTemp.createTemp('lyrics_kept');
    addTearDown(() => dir.delete(recursive: true));
    final track = _made('Timed', duration: const Duration(seconds: 10));
    var reply = http.Response('{"syncedLyrics":"[00:01.00]made up","duration":10}', 200);
    LyricsService service({bool words = false}) =>
        LyricsService(client: MockClient((_) async => reply), dir: () async => dir)..wordByWord = words;
    expect((await service().get(track))!.synced, isNotEmpty);
    reply = http.Response('[]', 404);
    expect((await service(words: true).get(track))?.synced, isNotEmpty);
    expect((await service().get(track))?.synced, isNotEmpty);
  });

  test('a position reported right after marking an episode is kept', () async {
    final dir = await Directory.systemTemp.createTemp('podcast_throttle');
    final library = await PodcastLibrary.load(dir);
    addTearDown(() async {
      await library.flush();
      await dir.delete(recursive: true);
    });
    final episode = Track(id: 'podcast:e', title: 'E', artist: 'S', origin: TrackOrigin.podcast, uri: 'https://a.invalid/e.mp3');
    const long = Duration(minutes: 30);
    library.report(episode, const Duration(minutes: 5), long);
    library.setPlayed(episode, false);
    library.report(episode, const Duration(minutes: 5, seconds: 2), long);
    expect(library.positionOf(episode), isNotNull);
  });

  test('a preloaded file the system cleared away is fetched again', () async {
    final dir = await Directory.systemTemp.createTemp('preload_gone');
    var asked = 0, broken = true;
    final preload = NextPreload((t, folder, c) async {
      asked++;
      return File(p.join(folder.path, t.title))..writeAsStringSync('x');
    }, () async {
      if (broken) throw const FileSystemException('not yet');
      return Directory(p.join(dir.path, 'next'));
    }, delay: Duration.zero);
    addTearDown(() async {
      preload.dispose();
      await dir.delete(recursive: true).then((_) {}, onError: (Object _) {});
    });
    preload.want(_made('B'), id: 'b');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // The folder can be had now: the same song is asked for again.
    broken = false;
    preload.want(_made('B'), id: 'b');
    await _until(() => preload.fileFor('b') != null);
    File(preload.fileFor('b')!).deleteSync();
    preload.want(_made('B'), id: 'b');
    await _until(() => preload.fileFor('b') != null);
    expect(asked, 2);
  });
}

/// One album, with these songs.
class _Albums extends AnySource {
  _Albums(super.tracks);
  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [
        OnlineResult(title: 'Same Name', subtitle: 'Band', kind: ResultKind.collection, collectionType: 'album', collectionId: '1'),
      ];
  @override
  Future<List<Track>> expand(OnlineResult result) async => tracks;
}
