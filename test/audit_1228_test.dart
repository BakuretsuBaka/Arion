// Regressions for the audit of 13de783.
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/game_songs.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/next_preload.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'jam_test.dart' show AnySource, FakePlayer, song;

Track _made(String title, {TrackOrigin origin = TrackOrigin.youtube, String? uri, String? albumId}) =>
    Track(id: origin == TrackOrigin.saavn ? 'saavn:$title' : 'else:$title', title: title, artist: 'Band', origin: origin, albumId: albumId, uri: uri ?? 'https://a.invalid/$title');

/// Takes no song called "Blocked", as a player with a blocked artist does.
class _Picky extends FakePlayer {
  @override
  void addToQueue(Track t, {bool next = false}) {
    if (t.title != 'Blocked') super.addToQueue(t, next: next);
  }
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(done(), isTrue);
}

void main() {
  Future<(FakePlayer, JamService, JamService, JamService)> jam({FakePlayer? player, List<OnlineSource> sources = const []}) async {
    player ??= FakePlayer();
    final host = JamService(player, sources, findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final a = JamService(FakePlayer(), const []), b = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await a.stop();
      await b.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await player.playQueue([song('One')]);
    expect(await a.join(host.code!, 'A'), isNull);
    expect(await b.join(host.code!, 'B'), isNull);
    return (player, host, a, b);
  }

  test('the same song queued twice is two rows, each removed and moved by its own', () async {
    final (player, host, a, b) = await jam(sources: [AnySource([song('Xylophone', artist: 'Band'), song('Yesterday', artist: 'Band')])]);
    final x = _made('Xylophone'), y = _made('Yesterday');
    await a.addFromAnywhere(x);
    await a.addFromAnywhere(y);
    await b.addFromAnywhere(x);
    await _until(() => a.upNext.length == 3 && b.upNext.length == 3);
    expect([for (final t in a.upNext) (t.title, t.yours)], [('Xylophone', true), ('Yesterday', true), ('Xylophone', false)]);
    // The first X, not the last one of that name.
    host.setAllowControl(false);
    await _until(() => !a.hostAllowsControl);
    a.removeSong(a.upNext.first);
    await _until(() => player.upNext.length == 2);
    expect([for (final t in player.upNext) t.title], ['Yesterday', 'Xylophone']);
    await _until(() => b.upNext.length == 2);
    expect([for (final t in b.upNext) (t.title, t.yours)], [('Yesterday', false), ('Xylophone', true)]);
  });

  test('a song the player refuses is not reported as added, and nothing is skipped', () async {
    final (player, _, a, _) = await jam(player: _Picky(), sources: [AnySource([song('Blocked', artist: 'Band')])]);
    await player.playQueue([song('One'), song('Two')]);
    expect(await a.addFromAnywhere(_made('Blocked'), now: true), isFalse);
    expect(player.current?.title, 'One');
    expect([for (final t in player.upNext) t.title], ['Two']);
  });

  test('a paused seek moves the other guests’ sliders', () async {
    final (player, _, a, b) = await jam();
    var told = 0;
    b.addListener(() => told++);
    await player.pause();
    await _until(() => !b.playing);
    final before = told;
    a.seek(const Duration(seconds: 40));
    await _until(() => b.position == const Duration(seconds: 40));
    expect(told, greaterThan(before));
  });

  test('no address into the host’s own network, whatever source it claims', () async {
    final (player, _, a, _) = await jam(sources: [_Saavn()]);
    for (final (i, address) in ['http://192.168.0.1/a.mp3', 'http://127.0.0.1:8/a.mp3', 'http://router.local/a.mp3'].indexed) {
      await a.addFromAnywhere(_made('Home $i', origin: TrackOrigin.saavn, uri: address));
    }
    expect(player.upNext, isEmpty);
    // A public one is taken.
    expect(await a.addFromAnywhere(_made('Public', origin: TrackOrigin.saavn, uri: 'https://cdn.invalid/a.mp3')), isTrue);
    expect([for (final t in player.upNext) t.title], ['Public']);
  });

  test('a private feed’s episode is not sent, however plain its file looks', () async {
    final (player, _, a, _) = await jam(sources: [AnySource([song('Secret Episode', artist: 'Band')])]);
    final episode = _made('Secret Episode', origin: TrackOrigin.podcast, uri: 'https://cdn.invalid/1.mp3', albumId: 'https://feeds.invalid/x?auth=abc');
    expect(await a.addFromAnywhere(episode), isFalse);
    // Nor is a song of that name put in its place.
    expect(player.upNext, isEmpty);
  });

  test('a lower-case search finds capitals beyond ASCII', () async {
    final dir = await Directory.systemTemp.createTemp('arion_songs');
    addTearDown(() => dir.delete(recursive: true));
    final songs = File(p.join(dir.path, 's'))..writeAsBytesSync(gzip.encode(utf8.encode('game\t1\t1\tРека Ängel\ngame\t1\t2\tOrdinary Song\n')));
    final albums = File(p.join(dir.path, 'a'))..writeAsBytesSync(gzip.encode(utf8.encode('{"albums": []}')));
    final list = p.join(dir.path, 'list');
    await packGameSongs(songs.path, albums.path, list);
    for (final query in ['река', 'ängel', 'ordinary']) {
      expect(await findGameSongs(list, query), hasLength(1), reason: query);
    }
  });

  test('a song saved from the list keeps its identity when its album is read', () async {
    const album = 'https://downloads.khinsider.com/game-soundtracks/album/game';
    const place = 'khinsider:$album#2-1-Theme';
    final source = KhinsiderSource(fetch: (_) async => jsonEncode({
      'name': 'Game',
      'tracks': [
        {'title': 'Theme', 'number': 1, 'url': '$album/1-01%2520Theme.mp3'},
        {'title': 'Theme', 'number': 1, 'url': '$album/2-01%2520Theme.mp3', 'duration': '1:00'},
      ],
    }))
      ..savedFromList = (_) => [Track(id: place, title: 'Theme', origin: TrackOrigin.khinsider, uri: place, discNumber: 2)];
    final songs = await source.album(album);
    // The second disc's, not the first's of the same name and number.
    expect([for (final t in songs) t.id], ['khinsider:$album/1-01%2520Theme.mp3', place]);
    expect(songs.last.duration, const Duration(minutes: 1));
  });

  test('the song that now plays first is the one fetched', () async {
    final asked = <String>[];
    final dir = await Directory.systemTemp.createTemp('arion_next');
    addTearDown(() => dir.delete(recursive: true).then<void>((_) {}, onError: (Object _) {}));
    final preload = NextPreload((t, folder, c) async {
      asked.add(t.title);
      // B doesn't end until it is given up.
      while (t.title == 'B' && !c.isCancelled) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return File(p.join(folder.path, t.title))..writeAsStringSync('x');
    }, () async => Directory(p.join(dir.path, 'n')), delay: Duration.zero);
    addTearDown(preload.dispose);
    ({String id, Track track}) n(String t) => (id: t, track: _made(t));
    preload.wantAll([n('A'), n('B')]);
    await _until(() => asked.contains('B'));
    preload.wantAll([n('A'), n('C'), n('B')]);
    await _until(() => asked.contains('C'));
  });
}

class _Saavn extends AnySource {
  _Saavn() : super(const []);
  @override
  String get id => 'saavn';
}
