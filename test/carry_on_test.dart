import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
  void finish() => completedController.add(true);
}

void main() {
  var wanted = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  Track song(String name) => Track(id: 'saavn:$name', title: name, artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$name');

  late _Quiet engine;
  late PlayerService player;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('arion_carry');
    final user = await UserLibrary.load(directory: dir);
    engine = _Quiet();
    player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    addTearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
  });

  Future<void> finish() async {
    engine.finish();
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  test('after the last song, a radio from it follows without what was just heard', () async {
    final asked = <String>[];
    player
      ..carryOnWanted = (() => true)
      ..findMoreMusic = (last) async {
        asked.add(last.title);
        return [song('a'), song('x'), song('y')];
      };
    await player.playQueue([song('a'), song('b')], start: 1);
    await finish();
    expect(asked, ['b']);
    expect(player.current!.title, 'x');
    expect(player.upNext.map((t) => t.title), ['y']);
  });

  test('nothing follows when it is off, or for a song played alone', () async {
    var asked = 0;
    var on = false;
    player
      ..carryOnWanted = (() => on)
      ..findMoreMusic = (last) async {
        asked++;
        return [song('x')];
      };
    await player.playQueue([song('a')]);
    await finish();
    on = true;
    await player.playQueue([song('b')], alone: true);
    await finish();
    expect(asked, 0);
    expect(player.current!.title, 'b');
  });

  test('a radio that arrives after something else was played is dropped', () async {
    final found = Completer<List<Track>>();
    player
      ..carryOnWanted = (() => true)
      ..findMoreMusic = (_) => found.future;
    await player.playQueue([song('a')]);
    await finish();
    await player.playQueue([song('mine')]);
    found.complete([song('x')]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(player.current!.title, 'mine');
  });

  for (final (change, then) in <(String, void Function())>[
    ('the radio setting is turned off', () => wanted = false),
    ('the end-of-song sleep timer is set', () => player.setSleepTimer(null, endOfSong: true)),
    ('a sleep timer runs out', () => player.setSleepTimer(Duration.zero)),
  ]) {
    test('nothing follows when $change during the lookup', () async {
      final found = Completer<List<Track>>();
      wanted = true;
      player
        ..carryOnWanted = (() => wanted)
        ..findMoreMusic = (_) => found.future;
      await player.playQueue([song('a')]);
      await finish();
      then();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      found.complete([song('x')]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(player.current!.title, 'a');
      expect(player.playing, isFalse);
    });
  }
}
