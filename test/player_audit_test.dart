import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/loudness.dart';
import 'package:arion/services/media_session.dart' show AudioFocus;
import 'package:arion/services/mp4_defragment.dart';
import 'package:arion/services/non_music_skips.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart' show UserLibrary;
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:audio_session/audio_session.dart' show AudioInterruptionEvent, AudioInterruptionType;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:path/path.dart' as p;

/// Like the real engine: a playlist, the jumps it was told to make, and
/// opening that can be held.
class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  var queued = <String>[];
  final seeks = <Duration>[];
  Completer<void>? hold, holdStop;
  String? broken;
  double rate = 1;
  @override
  Future<void> setRate(double rate) async => this.rate = rate;
  @override
  Future<void> stop() async {
    await holdStop?.future;
    queued = [];
    playingController.add(false);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    await hold?.future;
    if (broken != null && (playable as Media).uri.contains(broken!)) throw const SocketException('broken');
    queued = [(playable as Media).uri];
    startedAt = playable.start;
    playingController.add(play);
  }

  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> play() async => playingController.add(true);
  @override
  Future<void> playOrPause() async => playingController.add(!state.playing);
  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);
  final volumes = <double>[];
  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);
  @override
  Future<void> add(Media media) async => queued.add(media.uri);
  @override
  Future<void> remove(int index) async => queued.removeAt(index);

  void moveTo(Duration at) => positionController.add(at);

  void fail(String error) => errorController.add(error);

  /// The last song ends: nothing follows it.
  void finish() {
    completedController.add(true);
    playingController.add(false);
  }

  Duration? startedAt;

  /// The connection is gone: the engine calls that the end.
  void cut() {
    playingController.add(false);
    completedController.add(true);
    completedController.add(false);
  }

  void advance() {
    completedController.add(true);
    completedController.add(false);
    playlistController.add(Playlist([for (final u in queued) Media(u)], index: 1));
  }
}

/// Parts to skip, by song.
class _Skips extends NonMusicSkips {
  _Skips(this.parts) : super(File('unused'));
  final Map<String, List<SkipSegment>> parts;
  @override
  Future<List<SkipSegment>> segments(Track t) async => parts[t.id] ?? const [];
}

Track song(String n) => Track(id: n, title: n, origin: TrackOrigin.saavn, uri: 'https://example.invalid/$n.mp3');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late UserLibrary user;
  late _Engine engine;
  late PlayerService player;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion_player_audit');
    user = await UserLibrary.load(directory: dir);
    engine = _Engine();
    player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
  });
  tearDown(() async {
    player.dispose();
    // Writes still on their way would leave the folder "not empty" (Linux).
    await user.flush();
    user.dispose();
    for (var tries = 0; ; tries++) {
      try {
        await dir.delete(recursive: true);
        break;
      } on FileSystemException {
        if (tries == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  const early = SkipSegment(Duration.zero, Duration(seconds: 10));

  test('a song reached gaplessly has its own parts to skip, not the one before’s', () async {
    player
      ..gapless = true
      ..nonMusic = _Skips({'a': [early]});
    await player.playQueue([song('a'), song('b')], shuffled: false);
    await pumpEventQueue();
    engine.advance();
    await pumpEventQueue();
    expect(player.current!.title, 'b');
    engine.moveTo(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(engine.seeks, isEmpty);
  });

  group('a connection that breaks off', () {
    Track long(String n) => song(n).copyWith(duration: const Duration(minutes: 3));
    setUp(() => player.reconnectWaits = const [Duration.zero, Duration.zero, Duration.zero]);

    Future<void> cutAt(int seconds) async {
      engine
        ..moveTo(Duration(seconds: seconds - 1))
        ..moveTo(Duration(seconds: seconds));
      await pumpEventQueue();
      engine.cut();
      await pumpEventQueue();
    }

    test('opens the song again there instead of going on to the next', () async {
      await player.playQueue([long('a'), long('b')], shuffled: false);
      await cutAt(60);
      expect((player.current!.title, player.playing), ('a', true));
      expect(engine.startedAt, const Duration(seconds: 60));
    });

    test('at the same place again it was the end', () async {
      await player.playQueue([long('a'), long('b')], shuffled: false);
      await cutAt(60);
      await cutAt(60);
      expect(player.current!.title, 'b');
    });

    test('near the end it is over', () async {
      await player.playQueue([long('a'), long('b')], shuffled: false);
      await cutAt(178);
      expect(player.current!.title, 'b');
    });

    test('a server that is away for a moment doesn’t lose the place', () async {
      await player.playQueue([long('a'), long('b')], shuffled: false);
      await cutAt(60);
      // It opens, and then nothing comes: the engine still says zero.
      engine.moveTo(Duration.zero);
      await pumpEventQueue();
      engine.fail('Failed to open https://example.invalid/a.mp3');
      await pumpEventQueue();
      expect((player.current!.title, player.playing, engine.startedAt), ('a', true, const Duration(seconds: 60)));
    });

    test('a radio station is connected again', () async {
      final station = Track(id: 'radio:1', title: 'Station', origin: TrackOrigin.radio, uri: 'https://example.invalid/live');
      await player.playOne(station);
      await cutAt(100);
      expect((player.current!.title, player.playing, engine.startedAt), ('Station', true, null));
    });

    test('gives up after a few tries without internet, and stays at the song', () async {
      player
        ..autoSkip = true
        ..hasInternet = () async => false;
      await player.playQueue([long('a'), long('b')], shuffled: false);
      engine.broken = '.mp3';
      await cutAt(60);
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      expect((player.current!.title, player.position, player.lastError), ('a', const Duration(seconds: 60), 'No internet'));
    });
  });

  test('clearing the queue can be undone', () async {
    await player.playQueue([song('a'), song('b'), song('c')], shuffled: false);
    player.addToQueue(song('q'));
    player.clearQueued();
    expect([for (final t in player.queue) t.title], ['a', 'b', 'c']);
    player.undoClear();
    expect([for (final t in player.queue) t.title], ['a', 'q', 'b', 'c']);
    expect(player.queuedCount, 1);
    player.clearUpNext();
    player.undoClear();
    expect([for (final t in player.queue) t.title], ['a', 'q', 'b', 'c']);
    player.clearUpNext();
    await player.playQueue([song('x')]);
    expect(player.canUndoClear, isFalse);
  });

  test('undoing a clear keeps what happened since', () async {
    List<String> titles() => [for (final t in player.queue) t.title];
    await player.playQueue([song('a'), song('b'), song('c'), song('d')], shuffled: false);
    player.addToQueue(song('q'));
    player.clearQueued();
    await player.next();
    player.undoClear();
    expect(titles(), ['a', 'b', 'q', 'c', 'd']);
    expect((player.current!.title, player.queuedCount), ('b', 1));
    // One taken out and one added meanwhile.
    player.clearQueued();
    player.removeAt(2);
    player.addToQueue(song('r'));
    player.undoClear();
    expect(titles(), ['a', 'b', 'q', 'r', 'd']);
    player.clearUpNext();
    await player.next();
    player.undoClear();
    expect(titles().skip(titles().indexOf('q')), ['q', 'r', 'd']);
    expect([for (final t in titles()) if (t == 'd') t], hasLength(1));
  });

  test('a song that fails to open doesn’t begin where the one before did', () async {
    player.autoSkip = false;
    // Opened at a place, and not moved from it yet.
    await player.playQueue([song('a'), song('b')], shuffled: false, startAt: const Duration(seconds: 60));
    await pumpEventQueue();
    expect(engine.startedAt, const Duration(seconds: 60));
    engine.broken = 'b.mp3';
    await player.next();
    await pumpEventQueue();
    expect((player.current!.title, player.position), ('b', Duration.zero));
  });

  test('levelling turned on while a song is looked up measures nothing under its name', () async {
    final measured = <String>[];
    player.loudness = LoudnessService(dir, meter: (media) async {
      measured.add(p.basename(media.uri));
      return (lufs: -10.0, peak: 0.0);
    });
    await player.playQueue([song('a'), song('b')], shuffled: false);
    final hold = engine.holdStop = Completer<void>();
    final next = player.next();
    await pumpEventQueue();
    expect(player.current!.title, 'b');
    player.setAudioEffects(normalize: true);
    await pumpEventQueue();
    expect(measured, isEmpty);
    hold.complete();
    await next;
    await pumpEventQueue();
    expect(measured.first, 'b.mp3');
  });

  test('Audio Lab plays what was set while the song was looked up', () async {
    Track draft(double speed) => Track(
      id: 'remix:1', title: 'a', origin: TrackOrigin.remix, duration: Duration(seconds: 100 ~/ speed),
      remix: Remix(song('a').copyWith(duration: const Duration(seconds: 100)), RemixFx(speed: speed)),
    );
    final hold = engine.holdStop = Completer<void>();
    final preview = player.preview(draft(1));
    await pumpEventQueue();
    await player.updatePreview(draft(0.5));
    hold.complete();
    await preview;
    await pumpEventQueue();
    expect((engine.rate, player.duration), (0.5, const Duration(seconds: 200)));
  });

  test('a playlist’s play button knows its playlist is on', () async {
    final list = PlayContext.playlist('1', 'Mine');
    await player.playQueue([song('a'), song('b')], shuffled: false, context: list);
    expect((player.isOn(list), player.isOn(PlayContext.playlist('2', 'Mine')), player.isOn(null)), (true, false, false));
  });

  test('pausing while a broken song is about to be skipped keeps the next one from starting', () async {
    for (final pause in [false, true]) {
      player.autoSkip = true;
      engine.broken = 'a.mp3';
      await player.playQueue([song('a'), song('b')], shuffled: false);
      await pumpEventQueue();
      expect((player.current!.title, player.lastError == null), ('a', false));
      if (pause) await player.pause();
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      expect((player.current!.title, player.playing), pause ? ('a', false) : ('b', true));
    }
  });

  test('and one with parts of its own skips them', () async {
    player
      ..gapless = true
      ..nonMusic = _Skips({'b': [early]});
    await player.playQueue([song('a'), song('b')], shuffled: false);
    await pumpEventQueue();
    engine.advance();
    await pumpEventQueue();
    engine.moveTo(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(engine.seeks, [const Duration(seconds: 10)]);
  });

  test('turning the setting off stops the skipping of parts already found', () async {
    player.nonMusic = _Skips({'a': [early]});
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    player.nonMusic = null;
    engine.moveTo(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(engine.seeks, isEmpty);
  });

  test('a sleep timer that ends while a song is opening keeps it from playing', () async {
    engine.hold = Completer<void>();
    final opening = player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    player.setSleepTimer(const Duration(milliseconds: 30));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    engine.hold!.complete();
    await opening;
    await pumpEventQueue();
    expect(player.playing, isFalse);
  });

  test('pausing while a song is opening keeps it from playing, and play undoes that', () async {
    for (final (press, plays) in [
      (() => player.pause(), false),
      (() => player.toggle(), false),
      (() async {
        await player.pause();
        await player.play();
      }, true),
    ]) {
      engine.hold = Completer<void>();
      final opening = player.playQueue([song('a')], shuffled: false);
      await pumpEventQueue();
      expect(player.playingOrStarting, isTrue);
      await press();
      expect(player.playingOrStarting, plays);
      engine.hold!.complete();
      await opening;
      await pumpEventQueue();
      expect(player.playing, plays);
    }
  });

  test('a stream that fails while paused is fetched again but stays paused', () async {
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    await player.pause();
    await pumpEventQueue();
    engine.moveTo(const Duration(seconds: 5));
    await pumpEventQueue();
    engine.fail('tcp: connection reset by peer');
    // The engine is given a moment to reconnect by itself first.
    await Future<void>.delayed(const Duration(milliseconds: 5300));
    await pumpEventQueue();
    expect(engine.queued, ['https://example.invalid/a.mp3']);
    expect(player.playing, isFalse);
  });

  test('a song that nowhere online plays comes from your other device', () async {
    player.borrowFromPaired = (t, _) async => Track(id: t.id, title: t.title, origin: TrackOrigin.link, uri: '/borrowed/a.mp3');
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    engine.fail('Failed to open https://example.invalid/a.mp3');
    await pumpEventQueue();
    expect(engine.queued, ['/borrowed/a.mp3']);
    expect(player.current!.uri, 'https://example.invalid/a.mp3');
  });

  test('audio focus is asked for again after another app took it for good', () async {
    var asked = 0;
    final focus = AudioFocus(player, request: () => asked++, unknownIsForGood: true);
    player.addListener(focus.sync);
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    expect(asked, 1);

    // A call: paused, then carries on with the focus it still has.
    focus.interrupted(AudioInterruptionEvent(true, AudioInterruptionType.pause));
    await pumpEventQueue();
    expect(player.playing, isFalse);
    focus.interrupted(AudioInterruptionEvent(false, AudioInterruptionType.pause));
    await pumpEventQueue();
    expect(player.playing, isTrue);
    expect(asked, 1);

    // Another music app: nothing says when it ends.
    focus.interrupted(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
    await pumpEventQueue();
    expect(player.playing, isFalse);
    expect(asked, 1);
    await player.play();
    await pumpEventQueue();
    expect(player.playing, isTrue);
    expect(asked, 2);
  });

  test('iOS says when nothing should start again after an interruption', () async {
    var asked = 0;
    final focus = AudioFocus(player, request: () => asked++, unknownIsForGood: false);
    player.addListener(focus.sync);
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    focus.interrupted(AudioInterruptionEvent(true, AudioInterruptionType.unknown));
    await pumpEventQueue();
    focus.interrupted(AudioInterruptionEvent(false, AudioInterruptionType.unknown));
    await pumpEventQueue();
    expect(player.playing, isFalse);
    await player.play();
    await pumpEventQueue();
    expect(asked, 2);
  });

  group('a video saved as audio', () {
    List<int> words(List<int> values) {
      final data = ByteData(values.length * 4);
      for (var i = 0; i < values.length; i++) {
        data.setUint32(i * 4, values[i]);
      }
      return data.buffer.asUint8List();
    }

    List<int> box(String type, [List<int> body = const []]) => [...words([body.length + 8]), ...type.codeUnits, ...body];

    List<int> track(String kind, int at) => box('trak', [
      ...box('tkhd', words([0, 0, 0, 1, 0, 0])),
      ...box('mdia', [
        ...box('mdhd', words([0, 0, 0, 1000, 0])),
        ...box('hdlr', [...words([0, 0]), ...kind.codeUnits, ...List.filled(12, 0)]),
        ...box('minf', box('stbl', [
          ...box('stsd', words([0, 0])),
          ...box('stsz', words([0, 0, 1, 4])),
          ...box('stsc', words([0, 1, 1, 1, 1])),
          ...box('stco', words([0, 1, at])),
        ])),
      ]),
    ]);

    List<int> video() {
      List<int> moov(int base) => box('moov', [...box('mvhd', words([0, 0, 0, 1000, 0])), ...track('vide', base), ...track('soun', base + 4)]);
      final ftyp = box('ftyp', 'isom'.codeUnits);
      return [...ftyp, ...moov(ftyp.length + moov(0).length + 8), ...box('mdat', 'VVVVAAAA'.codeUnits)];
    }

    for (final extension in ['mp4', 'm4v']) {
      test('.$extension ends as .m4a with the sound only, for downloads and exports alike', () async {
        final file = File(p.join(dir.path, 'clip.$extension'))..writeAsBytesSync(video());
        final result = await finishAudioFile(file.path);
        expect(p.basename(result), 'clip.m4a');
        expect(file.existsSync(), isFalse);
        expect(String.fromCharCodes(File(result).readAsBytesSync()).contains('VVVV'), isFalse);
        expect(String.fromCharCodes(File(result).readAsBytesSync()).contains('AAAA'), isTrue);
      });
    }

    test('anything else keeps its name', () async {
      final file = File(p.join(dir.path, 'song.mp3'))..writeAsBytesSync([1, 2, 3]);
      expect(await finishAudioFile(file.path), file.path);
      expect(file.readAsBytesSync(), [1, 2, 3]);
    });
  });

  Future<File> downloaded(Track track) async {
    final file = File(p.join(dir.path, '${track.id}.mp3'))..writeAsBytesSync([1, 2, 3]);
    user.like(track);
    user.markDownloaded(track, file.path);
    return file;
  }

  test('one bad spot in a download leaves it playing', () async {
    final file = await downloaded(song('a'));
    var repairs = 0;
    player.onUnreadableDownload = (_) => repairs++;
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    engine.moveTo(const Duration(seconds: 60));
    await pumpEventQueue();
    engine.fail('Error while decoding stream #0:0');
    await Future<void>.delayed(const Duration(seconds: 1));
    engine.moveTo(const Duration(seconds: 63));
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    await pumpEventQueue();
    expect(engine.queued, [file.path]);
    expect(repairs, 0);
    expect(user.downloadedPath(song('a')), file.path);
    expect(player.lastError, isNull);
  });

  test('a download set aside plays again when the song can’t be had online', () async {
    final file = await downloaded(song('a'));
    user.markDownloadUnreadable(song('a'), file.path);
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    expect(engine.queued, ['https://example.invalid/a.mp3']);
    engine.fail('Failed to open https://example.invalid/a.mp3');
    await pumpEventQueue();
    expect(engine.queued, [file.path]);
    expect(user.downloadedPath(song('a')), file.path);
    expect(player.lastError, isNull);
    // Really broken: set aside again, and not taken back a second time.
    engine.fail('Failed to open ${file.path}');
    await pumpEventQueue();
    engine.fail('Failed to open https://example.invalid/a.mp3');
    await pumpEventQueue();
    expect(player.lastError, isNotNull);
    expect(user.downloadedPath(song('a')), isNull);
  });

  Track musify(String id) => Track(id: id, title: id, artist: 'A', origin: TrackOrigin.musify, uri: 'https://example.invalid/$id.mp3', duration: const Duration(minutes: 2));

  test('a bad last frame after a downloaded song has ended is nothing', () async {
    // The last of several: one song on its own goes back to its start instead.
    await downloaded(musify('z'));
    final file = await downloaded(musify('a'));
    player.setOfflineMode(true);
    await player.playQueue([musify('z'), musify('a')], start: 1, shuffled: false);
    await pumpEventQueue();
    engine.moveTo(const Duration(minutes: 2));
    await pumpEventQueue();
    engine.finish();
    await pumpEventQueue();
    engine.fail('Error while decoding stream #0:0');
    await Future<void>.delayed(const Duration(milliseconds: 3300));
    await pumpEventQueue();
    expect(player.lastError, isNull);
    expect(user.downloadedPath(musify('a')), file.path);
  });

  test('offline, a download that won’t open is kept and no server is blamed', () async {
    final file = await downloaded(musify('a'));
    player.setOfflineMode(true);
    await player.playQueue([musify('a')], shuffled: false);
    await pumpEventQueue();
    engine.fail('Failed to open ${file.path}');
    await pumpEventQueue();
    expect(player.lastError, 'Couldn’t play this song. Press Play to retry.');
    expect(user.downloadedPath(musify('a')), file.path);
  });

  test('following a Jam, the host’s speed counts and nothing is skipped here', () async {
    player.nonMusic = _Skips({'a': [early]});
    await player.setSpeed(2);
    await player.playQueue([song('a')], shuffled: false);
    await pumpEventQueue();
    await player.followJam(1);
    expect([engine.rate, player.clockRate], [1, 1]);
    engine.moveTo(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(engine.seeks, isEmpty);
    // The own speed waits for the end of it.
    await player.setSpeed(1.5);
    expect(engine.rate, 1);
    await player.followJam(null);
    expect([engine.rate, player.clockRate], [1.5, 1.5]);
  });

  test('songs and podcasts each keep their speed, radio has none', () async {
    Track one(String n, TrackOrigin origin) => Track(id: '$n$origin', title: n, origin: origin, uri: 'https://example.invalid/$n.mp3');
    final queue = [one('a', TrackOrigin.saavn), one('b', TrackOrigin.podcast), one('c', TrackOrigin.radio), one('d', TrackOrigin.saavn)];
    player.useSpeeds(1.25, 2);
    await player.playQueue(queue, shuffled: false);
    await pumpEventQueue();
    final heard = <double>[];
    for (var i = 0; i < queue.length; i++) {
      heard.add(engine.rate);
      expect(player.clockRate, engine.rate);
      await player.next();
      await pumpEventQueue();
    }
    expect(heard, [1.25, 2, 1, 1.25]);
    await player.playQueue([queue[1]], shuffled: false);
    await pumpEventQueue();
    await player.setSpeed(1.5);
    expect([engine.rate, player.musicSpeed, player.podcastSpeed], [1.5, 1.25, 1.5]);
  });

  test('episodes aren’t faded into each other', () async {
    player.fadeSeconds = 5;
    for (final (origin, fades) in [(TrackOrigin.saavn, true), (TrackOrigin.podcast, false)]) {
      Track one(String n) => Track(id: '$n$origin', title: n, origin: origin, uri: 'https://example.invalid/$n$origin.mp3', duration: const Duration(minutes: 3));
      await player.playQueue([one('a'), one('b')], shuffled: false);
      await pumpEventQueue();
      engine.volumes.clear();
      engine.moveTo(const Duration(minutes: 2, seconds: 58));
      await pumpEventQueue();
      expect(engine.volumes.any((v) => v < 100), fades, reason: '$origin');
    }
  });
}
