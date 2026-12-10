import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Track song(String n, {TrackOrigin origin = TrackOrigin.saavn}) =>
    Track(id: '${origin.name}:$n', title: n, origin: origin, uri: origin == TrackOrigin.local ? '/m/$n.mp3' : 'https://x.invalid/$n');

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  void say(bool playing) => playingController.add(playing);
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a song counts once enough of it was heard, if history is on', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_count');
    final user = await UserLibrary.load(directory: dir);
    final history = await ListeningHistory.load(File(p.join(dir.path, 'history.json')));
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final counter = PlayCounter(player, settings, history);
    addTearDown(() async {
      counter.dispose();
      player.dispose();
      user.dispose();
      await history.flush();
      await dir.delete(recursive: true);
    });
    Future<void> listen(int from, int to) async {
      for (var s = from; s <= to; s++) {
        player.position = Duration(seconds: s);
      }
    }

    expect(settings.recordHistory, isTrue, reason: 'on by default');
    settings.recordHistory = false;
    await player.playOne(song('a'));
    await pumpEventQueue();
    await listen(1, 40);
    expect(history.isEmpty, isTrue, reason: 'switched off');
    settings.recordHistory = true;
    await player.playOne(song('b'));
    await pumpEventQueue();
    await listen(0, 10);
    player.position = const Duration(seconds: 150); // skipping isn't listening
    await listen(151, 165);
    expect(history.isEmpty, isTrue);
    await listen(166, 190);
    expect(history.length, 1);
    await listen(0, 35); // again from the start
    expect(history.length, 2);
  });

  test('smart lists, saving and backups', () async {
    final dir = await Directory.systemTemp.createTemp('arion_history');
    addTearDown(() => dir.delete(recursive: true));
    final file = File(p.join(dir.path, 'history.json'));
    final history = await ListeningHistory.load(file);
    final now = DateTime(2026, 6, 1);
    void play(Track t, int daysAgo, int times) {
      for (var i = 0; i < times; i++) {
        history.record(t, now.subtract(Duration(days: daysAgo, minutes: -i)));
      }
    }

    play(song('forgotten'), 400, 9); // older than a year: gone
    play(song('old favourite'), 90, 4);
    play(song('still on'), 80, 5);
    play(song('still on'), 3, 2);
    play(song('new'), 2, 3);
    play(song('once'), 1, 1);
    play(song('mine', origin: TrackOrigin.local), 200, 3);

    List<String> titles(List<Track> l) => [for (final t in l) t.title];
    expect(titles(history.onRepeat(now)), ['new', 'still on']);
    expect(titles(history.repeatRewind(now)), ['old favourite', 'mine']);
    await history.flush();
    final again = await ListeningHistory.load(file);
    expect(again.length, history.length);
    expect(titles(again.repeatRewind(now)), ['old favourite', 'mine']);

    final other = await ListeningHistory.load(File(p.join(dir.path, 'other.json')));
    final backup = history.toBackup();
    expect((backup['tracks'] as Map).keys, isNot(contains('local:mine')));
    other.merge(backup);
    other.merge(backup); // twice adds nothing
    expect(other.length, (backup['plays'] as List).length);
    await other.flush();
    history.clear();
    await history.flush();
    expect((await ListeningHistory.load(file)).isEmpty, isTrue);
  });
}
