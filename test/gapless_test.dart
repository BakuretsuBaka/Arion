import 'dart:io';

import 'package:arion/services/next_preload.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart' show UserLibrary;
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

/// Keeps a playlist like the real engine and can move on to its next entry.
class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  var queued = <String>[];
  var loads = 0;
  @override
  Future<void> stop() async {
    queued = [];
    playingController.add(false);
  }

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    loads++;
    queued = [(playable as Media).uri];
    playingController.add(play);
  }

  @override
  Future<void> add(Media media) async => queued.add(media.uri);
  @override
  Future<void> remove(int index) async => queued.removeAt(index);

  /// The current song ends: "finished" first, then on to the next.
  void advance() {
    completedController.add(true);
    completedController.add(false);
    playlistController.add(Playlist([for (final u in queued) Media(u)], index: 1));
  }
}

Track song(String n) => Track(id: n, title: n, origin: TrackOrigin.saavn, uri: 'https://example.invalid/$n.mp3');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the next song is queued in the engine and taken over without reloading', () async {
    final dir = await Directory.systemTemp.createTemp('arion_gapless');
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine))
      ..gapless = true;
    addTearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    List<String> queued() => [for (final u in engine.queued) u.split('/').last.replaceAll('.mp3', '')];

    await player.playQueue([song('a'), song('b'), song('c')], shuffled: false);
    await pumpEventQueue();
    expect(queued(), ['a', 'b']);
    // A song added to the queue takes b's place behind the current one.
    player.addToQueue(song('x'), next: true);
    await pumpEventQueue();
    expect(queued(), ['a', 'x']);
    engine.advance();
    await pumpEventQueue();
    expect([player.current!.title, engine.loads], ['x', 1]);
    expect(queued(), ['x', 'b']);

    player.cycleRepeat(); // all
    player.cycleRepeat(); // one
    await pumpEventQueue();
    expect(queued(), ['x']);
    player.cycleRepeat();
    player.setSleepTimer(null, endOfSong: true);
    await pumpEventQueue();
    expect(queued(), ['x']);
    player.setSleepTimer(null);
    player.gapless = false;
    await pumpEventQueue();
    expect(queued(), ['x']);
  });

  test('a preloaded file takes the place of the queued link', () async {
    final dir = await Directory.systemTemp.createTemp('arion_gapless_preload');
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine))
      ..gapless = true
      ..preload = NextPreload(
        (track, folder, _) => File('${folder.path}/${track.id}-ready.mp3').writeAsString('x'),
        () async => Directory('${dir.path}/next'),
        delay: Duration.zero,
      );
    addTearDown(() async {
      player.dispose();
      // Not while the library is still being written there.
      await user.flushed();
      user.dispose();
      await dir.delete(recursive: true);
    });
    await player.playQueue([song('a'), song('b')], shuffled: false);
    player.duration = const Duration(minutes: 3);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await pumpEventQueue();
    expect(engine.queued.length, 2);
    expect(engine.queued.last, endsWith('b-ready.mp3'));
    // Loading ahead switched off: the engine still holds that file.
    player.preloadCount = () => 0;
    player.preloadCountChanged();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(File.fromUri(Uri.file(engine.queued.last)).existsSync(), isTrue);
  });

  test('a Jam’s host has the next five songs ready, anyone else one', () async {
    final dir = await Directory.systemTemp.createTemp('arion_jam_preload');
    final user = await UserLibrary.load(directory: dir);
    var hosting = false;
    final preload = NextPreload(
      (track, folder, _) => File('${folder.path}/ready.mp3').writeAsString('x'),
      () async => Directory('${dir.path}/next'),
      delay: Duration.zero,
    );
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Engine()))
      ..preload = preload
      ..preloadCount = () => hosting ? 5 : 1;
    addTearDown(() async {
      player.dispose();
      await user.flushed();
      user.dispose();
      await dir.delete(recursive: true);
    });
    final songs = [for (final id in 'abcdefgh'.split('')) song(id)];
    String ready() => [for (final s in songs) if (preload.fileFor(s.id) != null) s.title].join();
    await player.playQueue(songs, shuffled: false);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(ready(), 'b');
    hosting = true;
    player.jamChanged();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(ready(), 'bcdef');
    hosting = false;
    player.jamChanged();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ready(), 'b');
  });
}
