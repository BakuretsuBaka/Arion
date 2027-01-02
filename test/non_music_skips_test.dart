// The stand-in engine is driven from the test.
// ignore_for_file: invalid_use_of_protected_member
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/non_music_skips.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/waveform.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:shared_preferences/shared_preferences.dart';

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration(pitch: false));
  Media? opened;
  Media? added;
  @override
  Future<void> add(Media media) async => added = media;
  @override
  Future<void> remove(int index) async {}
  final seeks = <Duration>[];
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async => opened = playable as Media;
  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);
  @override
  Future<void> setRate(double value) async {}
  @override
  Future<void> setVolume(double value) async {}
}

void main() {
  Track yt(String id, {int seconds = 200}) =>
      Track(id: 'yt:$id', title: 'Song', artist: 'Band', origin: TrackOrigin.youtube, uri: 'x', duration: Duration(seconds: seconds));

  String answer(String id, List<Map<String, Object?>> segs) => jsonEncode([
        {'videoID': 'other00000x', 'segments': <Object>[]},
        {'videoID': id, 'segments': segs},
      ]);
  Map<String, Object?> seg(double a, double b, int votes, {int locked = 0, double length = 200, String category = 'music_offtopic'}) =>
      {'segment': [a, b], 'category': category, 'actionType': 'skip', 'votes': votes, 'locked': locked, 'videoDuration': length};

  test('asks with a short hash, keeps voted-up and locked parts, and unrated ones only when allowed', () async {
    final dir = Directory.systemTemp.createTempSync('nm');
    addTearDown(() => dir.deleteSync(recursive: true));
    Uri? asked;
    var calls = 0;
    final skips = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async {
      asked = u;
      calls++;
      return answer('abcdefghijk', [seg(0, 20, 5), seg(100, 110, 0), seg(120, 130, 0, locked: 1), seg(150, 160, -1, locked: 0), seg(170, 170.5, 3), seg(180, 190, 3, category: 'sponsor')]);
    });
    final prefix = sha256.convert(utf8.encode('abcdefghijk')).toString().substring(0, 5);
    final found = await skips.segments(yt('abcdefghijk'));
    expect(asked!.path, '/api/skipSegments/$prefix');
    expect(asked!.queryParameters['categories'], '["music_offtopic"]');
    expect([for (final s in found) (s.start.inSeconds, s.end.inSeconds)], [(0, 20), (120, 130)]);

    skips.unrated = true;
    expect([for (final s in await skips.segments(yt('abcdefghijk'))) s.start.inSeconds], [0, 100, 120]);
    expect(calls, 1, reason: 'the answer is kept');

    // Kept on disk too.
    await skips.idle;
    final again = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async => fail('asked again'));
    await again.load();
    expect((await again.segments(yt('abcdefghijk'))).length, 2);
  });

  test('the next song starts after its talking intro', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('nm-next');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    Track song(String id) => Track(id: 'yt:$id', title: id, artist: 'Band', origin: TrackOrigin.youtube, uri: file.path, openedFile: file.path, duration: const Duration(seconds: 200));
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    final asked = <Uri>[];
    final skips = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async {
      asked.add(u);
      // Only the second song has a talking start.
      return jsonEncode([{'videoID': 'bbbbbbbbbbb', 'segments': [seg(0, 20, 5)]}]);
    });
    player.nonMusic = skips;
    await player.playQueue([song('aaaaaaaaaaa'), song('bbbbbbbbbbb')]);
    await pumpEventQueue();
    expect(engine.opened!.start, isNull);
    expect(skips.known(song('bbbbbbbbbbb')), hasLength(1), reason: 'asked before it plays');
    await player.next();
    expect(engine.opened!.start, const Duration(seconds: 20));
    expect(engine.seeks, contains(const Duration(seconds: 20)));
    // Queued without a pause, it starts past its intro too.
    player.gapless = true;
    await player.playQueue([song('aaaaaaaaaaa'), song('bbbbbbbbbbb')]);
    await pumpEventQueue();
    expect(engine.added!.start, const Duration(seconds: 20));
    player.dispose();
    await skips.idle;
    await user.flush();
  });

  test('nothing is skipped in another recording than the video', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('nm-other');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    final video = Track(id: 'yt:bbbbbbbbbbb', title: 'Song', artist: 'Band', origin: TrackOrigin.youtube, uri: file.path, openedFile: file.path, duration: const Duration(seconds: 200));
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    final skips = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async => answer('bbbbbbbbbbb', [seg(100, 120, 5)]));
    player.nonMusic = skips;
    await player.playQueue([video]);
    await pumpEventQueue();
    engine.playingController.add(true);
    // What plays is half a minute longer than the video the times are for.
    engine.durationController.add(const Duration(seconds: 230));
    await pumpEventQueue();
    engine.positionController.add(const Duration(seconds: 101));
    await pumpEventQueue();
    expect(engine.seeks, isNot(contains(const Duration(seconds: 120))));
    engine.durationController.add(const Duration(seconds: 200));
    await pumpEventQueue();
    engine.positionController.add(const Duration(seconds: 102));
    await pumpEventQueue();
    expect(engine.seeks, contains(const Duration(seconds: 120)));
    player.dispose();
    await skips.idle;
    await user.flush();
  });

  test('ignores songs that are not YouTube videos, a failing service, and segments for a different length', () async {
    final dir = Directory.systemTemp.createTempSync('nm');
    addTearDown(() => dir.deleteSync(recursive: true));
    final skips = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async => answer('abcdefghijk', [seg(0, 20, 5, length: 300)]));
    expect(await skips.segments(Track(id: 'local:/a.mp3', title: 'a', artist: 'b', origin: TrackOrigin.local, uri: '/a.mp3')), isEmpty);
    expect(await skips.segments(yt('abcdefghijk', seconds: 200)), isEmpty);
    expect((await skips.segments(yt('abcdefghijk', seconds: 301))).length, 1);

    final broken = NonMusicSkips(File('${dir.path}/b.json'), get: (u) async => throw const SocketException('down'));
    expect(await broken.segments(yt('abcdefghijk')), isEmpty);
    final offline = NonMusicSkips(File('${dir.path}/c.json'), get: (u) async => null);
    expect(await offline.segments(yt('abcdefghijk')), isEmpty);
  });

  test('an ending that isn’t music ends the song, whatever repeat and the sleep timer say', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('nm-end');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    Track song(String id) => Track(id: 'yt:$id', title: id, artist: 'Band', origin: TrackOrigin.youtube, uri: file.path, openedFile: file.path, duration: const Duration(seconds: 200));
    final user = await UserLibrary.load(directory: dir);
    final engine = _Pausing();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    player.nonMusic = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async => answer('aaaaaaaaaaa', [seg(180, 200, 5)]));

    // The engine's streams drop a place it has just reported.
    var at = 181;
    Future<void> reachOutro() async {
      await pumpEventQueue();
      engine.playingController.add(true);
      engine.durationController.add(const Duration(seconds: 200));
      await pumpEventQueue();
      // Past the second in which a skip isn't made again.
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      engine.positionController.add(Duration(seconds: at++));
      await pumpEventQueue();
    }

    await player.playQueue([song('aaaaaaaaaaa'), song('bbbbbbbbbbb')], shuffled: false);
    player.repeat = LoopMode.one;
    engine.opens = 0;
    await reachOutro();
    expect([player.current!.id, engine.opens], ['yt:aaaaaaaaaaa', 1]);

    player.repeat = LoopMode.off;
    player.setSleepTimer(null, endOfSong: true);
    engine.opens = 0;
    await reachOutro();
    expect([player.current!.id, player.playing, player.sleepAfterSong, engine.opens], ['yt:aaaaaaaaaaa', false, false, 0]);
    // Play starts it again, as after a song played out.
    await player.play();
    await pumpEventQueue();
    expect([player.current!.id, engine.opens], ['yt:aaaaaaaaaaa', 1]);
    player.dispose();
    await user.flush();
  });

  test('silence around a file is skipped at both ends', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('silence');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    Track song(String id) => Track(id: 'local:$id', title: id, artist: 'Band', origin: TrackOrigin.local, uri: file.path, openedFile: file.path, duration: const Duration(seconds: 200));
    final user = await UserLibrary.load(directory: dir);
    final engine = _Pausing();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    // Sound from second 5 to second 180.
    final waveforms = WaveformService(dir, meter: (_) async => [for (var i = 1; i <= 2000; i++) (i / 10, i > 50 && i <= 1800 ? -12.0 : -70.0)]);
    addTearDown(waveforms.dispose);
    await waveforms.readSilence('local:a', file.path);
    player.silence = waveforms;

    await player.playQueue([song('a'), song('b')], shuffled: false);
    expect(engine.opened!.start, const Duration(seconds: 5));
    await pumpEventQueue();
    engine.playingController.add(true);
    engine.durationController.add(const Duration(seconds: 200));
    await pumpEventQueue();
    engine.positionController.add(const Duration(seconds: 179));
    await pumpEventQueue();
    expect(player.current!.id, 'local:a');
    engine.positionController.add(const Duration(seconds: 181));
    await pumpEventQueue();
    expect(player.current!.id, 'local:b');
    player.dispose();
    await user.flush();
  });

  test('where the sound is, short or no silences left alone', () {
    List<Level> levels(int from, int to) => [for (var i = 1; i <= 100; i++) (i / 10, i > from && i <= to ? -20.0 : -70.0)];
    expect(WaveformService.silenceIn(levels(20, 70)), (start: const Duration(seconds: 2), end: const Duration(seconds: 7)));
    expect(WaveformService.silenceIn(levels(3, 97)), (start: Duration.zero, end: null));
    expect(WaveformService.silenceIn(levels(0, 0)), (start: Duration.zero, end: null));
  });
}

class _Pausing extends _Engine {
  var opens = 0;
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opens++;
    await super.open(playable, play: play);
  }

  @override
  Future<void> pause() async => playingController.add(false);
}
