import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/loudness.dart';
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
  void at(int seconds) {
    playingController.add(true);
    positionController.add(Duration(seconds: seconds));
  }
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

  test('Next on the last song starts the radio, looked up while the song plays', () async {
    final asked = <String>[];
    player
      ..carryOnWanted = (() => true)
      ..findMoreMusic = (last) async {
        asked.add(last.title);
        return [song('a'), song('x'), song('y')];
      };
    await player.playQueue([song('a'), song('b')], start: 0);
    Future<void> at(int seconds) async {
      engine.at(seconds);
      await pumpEventQueue();
    }

    await at(20);
    expect(asked, isEmpty);
    await player.next();
    expect(player.current!.title, 'b');
    await at(5);
    expect(asked, isEmpty);
    await at(20);
    await at(30);
    expect(asked, ['b']);
    await player.next();
    expect([player.current!.title, ...player.upNext.map((t) => t.title)], ['x', 'y']);
    expect(asked, ['b']);
  });

  test('Next leaves the last song alone when nothing is found, and looks again', () async {
    var found = <Track>[], asked = 0;
    player
      ..carryOnWanted = (() => true)
      ..findMoreMusic = (_) async {
        asked++;
        return found;
      };
    await player.playQueue([song('a')]);
    await player.next();
    expect((player.current!.title, asked), ('a', 1));
    found = [song('x')];
    await player.next();
    expect((player.current!.title, asked), ('x', 2));
  });

  test('a song picked while Next still looks is not replaced', () async {
    final found = Completer<List<Track>>();
    player
      ..carryOnWanted = (() => true)
      ..findMoreMusic = (_) => found.future;
    await player.playQueue([song('a')]);
    final next = player.next();
    await player.playQueue([song('mine')]);
    found.complete([song('x')]);
    await next;
    expect(player.current!.title, 'mine');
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

  test('an album played in order keeps one level; other songs get their own', () async {
    final dir = await Directory.systemTemp.createTemp('arion_album_level');
    addTearDown(() => dir.delete(recursive: true));
    final loudness = LoudnessService(dir, meter: (media) async => media.uri.endsWith('quiet') ? (lufs: -20.0, peak: -12.0) : (lufs: -8.0, peak: -1.0));
    Track on(String name, String album) =>
        Track(id: 'saavn:$name', title: name, artist: 'Band', album: album, origin: TrackOrigin.saavn, uri: 'https://a.invalid/$name');
    await loudness.measure('saavn:loud', Media('https://a.invalid/loud'));
    await loudness.measure('saavn:quiet', Media('https://a.invalid/quiet'));
    player
      ..loudness = loudness
      ..setAudioEffects(normalize: true);
    await player.playQueue([on('loud', 'One'), on('quiet', 'One')], start: 0, shuffled: false);
    final first = player.level;
    await player.playQueue([on('loud', 'One'), on('quiet', 'One')], start: 1, shuffled: false);
    expect(player.level, first);
    await player.playQueue([on('quiet', 'Two'), on('loud', 'Three')], start: 0, shuffled: false);
    expect(player.level, greaterThan(first));
    // Another artist's album of the same name is another album.
    await player.playQueue([on('quiet', 'One'), on('loud', 'One').copyWith(artist: 'Other')], start: 0, shuffled: false);
    expect(player.level, greaterThan(first));
    loudness.save();
  });
}
