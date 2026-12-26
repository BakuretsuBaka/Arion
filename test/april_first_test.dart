import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/april_first.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:shared_preferences/shared_preferences.dart';

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());

  /// The song has played out.
  void finish() => completedController.add(true);

  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
  @override
  Future<void> stop({bool notify = true}) async {}
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> play() async => playingController.add(true);
  @override
  Future<void> seek(Duration duration) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode) async {}
  @override
  Future<void> add(Media media) async {}
  @override
  Future<void> remove(int index) async {}
}

/// Resolves the song of the day without asking anyone.
class _Resolver extends StreamResolver {
  _Resolver({this.fails = false}) : super(MusifySource(), YtDlp(), KhinsiderSource());
  final bool fails;

  @override
  Future<ResolvedStream> resolve(Track t, {String? excludeFormat}) async {
    if (t.origin != TrackOrigin.youtube) return super.resolve(t, excludeFormat: excludeFormat);
    if (fails) throw StateError('not today');
    return const ResolvedStream('https://example.invalid/roll.m4a');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('due only on the first of April, once a year', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var now = DateTime(2027, 3, 31, 23, 59);
    final april = AprilFirst(prefs, now: () => now);
    expect(april.due, isFalse);
    now = DateTime(2027, 4, 1);
    expect(april.due, isTrue);
    april.done();
    expect(april.due, isFalse);
    now = DateTime(2028, 4, 1);
    expect(april.due, isTrue);
    now = DateTime(2028, 4, 2);
    expect(april.due, isFalse);
  });

  Future<(PlayerService, AprilFirst, UserLibrary, Track Function(String), _Engine)> setup({bool fails = false}) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('april');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    Track song(String n) => Track(id: 'local:$n', title: n, artist: 'Band', origin: TrackOrigin.local, uri: file.path, openedFile: file.path);
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, _Resolver(fails: fails), player: Player(platformPlayer: engine));
    final april = AprilFirst(await SharedPreferences.getInstance(), now: () => DateTime(2027, 4, 1, 12));
    player.aprilFirst = april;
    addTearDown(() async {
      player.dispose();
      await user.flush();
    });
    return (player, april, user, song, engine);
  }

  const rick = 'yt:lYBUbBu4W08';

  test('it plays before your song, is not history, and is gone once skipped', () async {
    final (player, april, user, song, _) = await setup();
    await player.playQueue([song('a'), song('b')], start: 0, shuffled: false);
    await pumpEventQueue();
    expect(player.queue.map((t) => t.id), [rick, 'local:a', 'local:b']);
    expect(player.current!.id, rick);
    expect(player.isPrank(player.current!), isTrue);
    expect(user.recent, isEmpty);
    expect(april.due, isFalse);
    await player.next();
    await pumpEventQueue();
    expect(player.queue.map((t) => t.id), ['local:a', 'local:b']);
    expect(player.current!.id, 'local:a');
    expect(user.recent.map((r) => r.track?.id), ['local:a']);
    // Once a year: the next pick is just the song.
    await player.playQueue([song('b')]);
    expect(player.current!.id, 'local:b');
  });

  test('played to its end with repeat one on, your song still comes', () async {
    final (player, _, _, song, engine) = await setup();
    player.repeat = LoopMode.one;
    await player.playQueue([song('a')]);
    await pumpEventQueue();
    engine.finish();
    await pumpEventQueue();
    expect(player.current!.id, 'local:a');
    expect(player.queue.length, 1);
  });

  test('if it cannot be had, your song plays at once and the day is not used up', () async {
    final (player, april, _, song, _) = await setup(fails: true);
    await player.playQueue([song('a')]);
    await pumpEventQueue();
    expect(player.current!.id, 'local:a');
    expect(player.queue.length, 1);
    expect(april.due, isTrue);
  });

  test('play on the song left from last time counts, and it picks up where it was', () async {
    final (player, april, user, song, _) = await setup();
    player.aprilFirst = null;
    await player.playQueue([song('a')]);
    await pumpEventQueue();
    final saved = player.sessionSnapshot();
    await player.pause();
    await pumpEventQueue();
    player.aprilFirst = april;
    await player.adoptSession(saved!);
    await player.toggle();
    await pumpEventQueue();
    expect(player.current!.id, rick);
    await player.next();
    await pumpEventQueue();
    expect([player.current!.id, player.queue.length], ['local:a', 1]);
    expect(user.recent.first.track?.id, 'local:a');
  });

  test('not offline, in a Jam, on radio, or for a preview', () async {
    final (player, april, _, song, _) = await setup();
    player.inJam = () => true;
    await player.playQueue([song('a')]);
    expect(player.current!.id, 'local:a');
    player.inJam = null;
    await player.playQueue([song('b')], preview: true);
    expect(player.current!.id, 'local:b');
    expect(april.due, isTrue);
  });

  test('offline only with a copy you downloaded, from whichever source', () async {
    final (player, april, user, song, _) = await setup();
    player.setOfflineMode(true);
    await player.playQueue([song('a')]);
    await pumpEventQueue();
    expect([player.current!.id, april.due], ['local:a', true]);
    final file = File(song('a').uri!);
    final mine = Track(id: 'saavn:r', title: 'Never Gonna Give You Up', artist: 'Rick Astley', origin: TrackOrigin.saavn, uri: 'https://example.invalid/r');
    // Downloads are of songs you liked or keep offline.
    user.toggleLike(mine);
    user.markDownloaded(mine, file.path);
    await player.playQueue([song('a')]);
    await pumpEventQueue();
    expect(player.queue.map((t) => t.id), ['saavn:r', 'local:a']);
    expect(player.isPrank(player.current!), isTrue);
    // Your own entry of it is not the joke.
    expect(player.isPrank(user.downloadedTracksForDisplay.single), isFalse);
    expect(april.due, isFalse);
  });

  test('other versions are not taken for it', () {
    Track named(String title, [String artist = 'Rick Astley']) => Track(id: title, title: title, artist: artist, origin: TrackOrigin.saavn);
    expect(AprilFirst.isIt(named('Never Gonna Give You Up (2022 Remaster)')), isTrue);
    expect(AprilFirst.isIt(named('Never Gonna Give You Up (Instrumental)')), isFalse);
    expect(AprilFirst.isIt(named('Never Gonna Give You Up', 'A Tribute Band')), isFalse);
  });
}
