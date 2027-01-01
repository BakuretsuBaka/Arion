import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  Completer<void>? hold, holdStop;
  bool broken = false;
  Media? opened;
  Duration? sought;
  @override
  Future<void> stop() async {
    final wait = holdStop;
    holdStop = null;
    if (wait != null) await wait.future;
    playingController.add(false);
  }
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> playOrPause() async => playingController.add(true);
  @override
  Future<void> seek(Duration d) async => sought = d;
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final wait = hold;
    hold = null;
    if (wait != null) await wait.future;
    if (broken && (playable as Media).uri.contains('/7')) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      throw StateError('no such stream');
    }
    opened = playable as Media;
    sought = null;
    playingController.add(play);
  }
}

Track song(int n) => Track(id: 'saavn:$n', title: 'Song $n', artist: 'A', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n', duration: const Duration(minutes: 3));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late UserLibrary user;
  late _Engine engine;
  late PlayerService player;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('arion_audit1225');
    user = await UserLibrary.load(directory: dir);
    engine = _Engine();
    player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
  });
  tearDown(() async {
    player.dispose();
    await user.flush();
    user.dispose();
  });

  /// Another device's queue holding song [n].
  Future<Map<String, dynamic>> sessionOf(int n) async {
    await player.playQueue([song(n)]);
    return player.sessionSnapshot()!;
  }

  test('a handoff that plays says so; one that can’t leaves this device as it was', () async {
    final good = await sessionOf(1), bad = await sessionOf(7);
    await player.playQueue([song(2)]);
    expect(await player.takeSession(good), isTrue);
    expect(player.current?.id, 'saavn:1');

    await player.playQueue([song(2)]);
    engine.broken = true;
    player.handoffTimeout = const Duration(seconds: 2);
    expect(await player.takeSession(bad, since: player.playRequests), isFalse);
    expect(player.current?.id, 'saavn:2');

    // Offline without the song: not even touched.
    player.setOfflineMode(true);
    expect(await player.takeSession(good), isFalse);
    expect(player.current?.id, 'saavn:2');
    player.setOfflineMode(false);

    player.inJam = () => true;
    expect(await player.takeSession(good), isFalse);
  });

  test('a song picked while a handoff is being set up stays', () async {
    final incoming = await sessionOf(1);
    await player.playQueue([song(2)]);
    final wait = engine.holdStop = Completer<void>();
    final take = player.takeSession(incoming);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final pick = player.playQueue([song(3)]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    wait.complete();
    await pick;
    expect(await take, isNull, reason: 'picked something else, which is no failure');
    expect(player.current?.id, 'saavn:3');
  });

  test('a failed handoff onto an empty player is not there after a restart', () async {
    final incoming = await sessionOf(7);
    final file = File('${dir.path}/session.json');
    final empty = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Engine()..broken = true))
      ..setSessionFile(file);
    addTearDown(empty.dispose);
    expect(await empty.takeSession(incoming), isFalse);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(empty.current, isNull);
    expect(file.existsSync() && file.readAsStringSync().contains('saavn:7'), isFalse);
  });

  test('a song started over is a new playing of it', () async {
    final first = songKey(await sessionOf(1));
    await player.playQueue([song(1)]);
    await Future<void>.delayed(Duration.zero);
    expect(await player.remote('pause', null, only: first), isFalse);
    expect(await player.remote('seek', 1000, only: first), isFalse);
    expect(await player.remote('seek', 1000, only: player.nowPlaying()!['song'] as String), isTrue);
  });

  test('a remote pause meant for one song leaves another alone', () async {
    final first = songKey(await sessionOf(1));
    await player.playQueue([song(2)]);
    await Future<void>.delayed(Duration.zero);
    expect(await player.remote('pause', null, only: first), isFalse);
    expect(player.playing, isTrue);
    expect(await player.remote('pause', null, only: songKey(player.sessionSnapshot())), isTrue);
  });

  test('a song picked while the recap’s is loading is yours', () async {
    await player.playQueue([song(1)]);
    final wait = engine.hold = Completer<void>();
    final preview = player.preview(song(9));
    await Future<void>.delayed(Duration.zero);
    final before = player.playRequests;
    await player.playQueue([song(2), song(3)]);
    wait.complete();
    await preview;
    expect(player.previewing, isFalse);
    expect(player.playRequests, before + 1);
    await player.endPreview();
    expect(player.current?.id, 'saavn:2');
  });

  for (final prior in [false, true]) {
    test('closing a loading preview restores an adoptable ${prior ? 'paused' : 'empty'} player', () async {
      if (prior) {
        await player.playQueue([song(1)]);
        await player.pause();
        await pumpEventQueue();
      }
      final wait = engine.holdStop = Completer<void>();
      final preview = player.preview(song(9));
      await pumpEventQueue();
      expect(player.previewing, isTrue);
      expect(player.buffering, isTrue);

      await player.endPreview();
      wait.complete();
      await preview;
      await pumpEventQueue();
      expect(player.current?.id, prior ? 'saavn:1' : null);
      expect(player.previewing, isFalse);
      expect(player.previewAudio, isFalse);
      expect(player.buffering, isFalse);
      expect(player.playing, isFalse);

      await player.adoptSession({
        'order': [song(2).toJson()],
        'index': 0,
        'positionMs': 5000,
      });
      expect(player.current?.id, 'saavn:2');
      expect(player.position, const Duration(seconds: 5));
    });
  }

  for (final target in [Duration.zero, const Duration(seconds: 90)]) {
    test('the latest seek to $target survives playback recovery', () async {
      final looking = Completer<void>();
      final replacement = Completer<Track>();
      player.findReplacements = (_) async* {
        looking.complete();
        yield await replacement.future;
      };
      engine.broken = true;
      final loading = player.playQueue([song(7)], startAt: const Duration(seconds: 45));
      await looking.future.timeout(const Duration(seconds: 5));
      await player.seek(target);
      replacement.complete(song(8));
      await loading;
      expect(player.lastError, isNull);
      expect(engine.opened?.uri, contains('/8'));
      expect(engine.opened?.start, target == Duration.zero ? null : target);
      expect(engine.sought, target == Duration.zero ? null : target);
    });
  }

  test('Next, Previous and a handoff drop a link still being looked up', () async {
    await player.playQueue([song(1), song(2)]);
    var n = player.playRequests;
    await player.next();
    expect(player.playRequests, greaterThan(n));
    n = player.playRequests;
    await player.previous();
    expect(player.playRequests, greaterThan(n));
    n = player.playRequests;
    await player.takeSession(player.sessionSnapshot()!);
    expect(player.playRequests, greaterThan(n));
  });

  test('a handed-over song brings no old album with it', () async {
    await player.playQueue([song(1)], context: const PlayContext(kind: 'album', title: 'Old album'));
    final s = player.sessionSnapshot()!..remove('context');
    await player.takeSession(s);
    expect(player.playingContext, isNull);
  });

  test('a code with very long names can still be read', () {
    for (final name in ['a' * 320, '😀' * 320, 'ä' * 400]) {
      expect(SongCode.decode(SongCode(title: name, artist: name).encode()), isNotNull);
    }
  });

  test('a backup holds the picture of a song you haven’t liked', () async {
    user.addRecent(song(5));
    await user.setCover(song(5).id, Uint8List.fromList([1, 2, 3]));
    final data = await user.exportData();
    expect((data['songCovers'] as Map).keys, ['saavn:5']);
    final other = await UserLibrary.load(directory: Directory.systemTemp.createTempSync('arion_audit1225b'));
    await other.importData(data);
    expect(other.coverPath('saavn:5'), isNotNull);
    await other.flush();
    other.dispose();
  });
}
