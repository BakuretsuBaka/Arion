// Regressions for the audit of f0494d5.
import 'dart:io';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/play_queue.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/listenbrainz.dart';
import 'package:arion/services/open_files.dart';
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

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> seek(Duration duration) async {}
  @override
  Future<void> play() async => playingController.add(true);
  @override
  Future<void> playOrPause() async => playingController.add(true);
}

Track _song(String title) => Track(id: 'saavn:$title', title: title, artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$title');

class _RecordingScrobbler extends ListenBrainz {
  _RecordingScrobbler(super.settings);
  int listens = 0;
  @override
  Future<void> playingNow(Track t) async {}
  @override
  Future<void> listened(Track t, DateTime at) async { listens++; }
}

File? _historyFile;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('clearing what is next up keeps every song you queued, wherever it is', () {
    final list = [for (final t in ['a', 'b', 'c', 'd']) _song(t)];
    final queue = PlayQueue()..replace([...list], [...list]);
    queue.index = 0;
    queue.addToQueue([_song('mine')]);
    // Dragged down among the list's songs.
    expect(queue.move(1, 3), isTrue);
    expect(queue.clearUpNext(), isTrue);
    expect([for (final t in queue.order) t.title], ['a', 'mine']);
    expect(queue.queuedCount, 1);
  });

  Future<(PlayerService, SettingsService, ListeningHistory)> playing({
    ListenBrainz Function(SettingsService)? scrobbler,
    Duration? length,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_paused');
    final user = await UserLibrary.load(directory: dir);
    final history = await ListeningHistory.load(_historyFile = File(p.join(dir.path, 'history.json')));
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final counter = PlayCounter(player, settings, history, scrobbler?.call(settings));
    addTearDown(() async {
      counter.dispose();
      player.dispose();
      user.dispose();
      await history.flush();
      await dir.delete(recursive: true).then((_) {}, onError: (Object _) {});
    });
    await player.playQueue([_song('one').copyWith(duration: length), _song('two')]);
    await pumpEventQueue();
    return (player, settings, history);
  }

  void listen(PlayerService player, int from, int to) {
    for (var s = from; s <= to; s++) {
      player.position = Duration(seconds: s);
    }
  }

  int heard(ListeningHistory history) => (((history.toSync((id) => id)['plays'] as List).single as List)[2] as int) ~/ 1000;

  test('what was heard is saved on pausing, and stops counting with history off', () async {
    final (player, settings, history) = await playing();
    listen(player, 1, 40);
    final before = history.syncMark;
    await player.pause();
    await pumpEventQueue();
    expect(history.syncMark, isNot(before));
    final noted = heard(history);
    settings.recordHistory = false;
    await player.play();
    await pumpEventQueue();
    listen(player, 41, 80);
    expect(heard(history), noted);
    // Back on, only from here.
    settings.recordHistory = true;
    listen(player, 81, 90);
    expect(heard(history), noted + 10);
  });

  test('same-song preview never earns ordinary listening or scrobble time', () async {
    late _RecordingScrobbler scrobbler;
    const length = Duration(seconds: 80);
    final (player, _, history) = await playing(
      length: length,
      scrobbler: (settings) => scrobbler = _RecordingScrobbler(settings),
    );
    int plays() => (history.toSync((id) => id)['plays'] as List).length;
    listen(player, 1, 6);
    await player.preview(_song('one').copyWith(duration: length), at: const Duration(seconds: 50));
    await pumpEventQueue();
    listen(player, 51, 73);
    expect(plays(), 0);
    expect(scrobbler.listens, 0);
    await player.endPreview();
    await pumpEventQueue();
    player.position = const Duration(seconds: 6);
    listen(player, 7, 24);
    expect(plays(), 0);
    expect(scrobbler.listens, 0);
    listen(player, 25, 45);
    expect(plays(), 1);
    expect(scrobbler.listens, 1);
    expect(heard(history), inInclusiveRange(30, 45));
  });

  test('a preview does not split a play already counted in history', () async {
    final (player, _, history) = await playing();
    listen(player, 1, 40);
    final before = heard(history);
    await player.preview(_song('one'), at: const Duration(seconds: 70));
    await pumpEventQueue();
    listen(player, 71, 105);
    await player.endPreview();
    await pumpEventQueue();
    player.position = const Duration(seconds: 40);
    listen(player, 41, 50);
    expect(heard(history), before + 10);
  });

  test('a seek or a queue change while paused counts as the newer state', () async {
    final (player, _, _) = await playing();
    await player.pause();
    await pumpEventQueue();
    int at() => player.sessionSnapshot()!['at'] as int;
    Future<void> changes(Future<void> Function() change) async {
      final before = at();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await change();
      expect(at(), greaterThan(before));
    }

    await changes(() => player.seek(const Duration(seconds: 30)));
    player.addToQueue(_song('three'));
    await changes(() async => player.move(1, 2));
    await changes(() async => player.clearUpNext());
  });

  test('two songs started in the same millisecond on two devices are two plays', () async {
    final (_, _, history) = await playing();
    final at = DateTime.now();
    history.record(_song('Alpha'), at);
    history.mergeSynced({
      'tracks': {'saavn:Bravo': _song('Bravo').toPortableJson()},
      'plays': [['saavn:Bravo', at.millisecondsSinceEpoch, 5000]],
    }, local: (_) => null);
    final plays = history.toSync((id) => id)['plays'] as List;
    expect([for (final play in plays) (play as List).first], unorderedEquals(['saavn:Alpha', 'saavn:Bravo']));
  });

  test('files handed over one by one are opened together', () async {
    final opened = <List<String>>[];
    var begun = 0;
    final batch = LinkBatch(() {
      begun++;
      return opened.add;
    }, quiet: const Duration(milliseconds: 40));
    batch.add('b');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    batch.add('a');
    batch.add('b');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(opened, [['a', 'b']]);
    // Claimed once, as the first one arrived.
    expect(begun, 1);
  });
  test('clearing the queue also takes the songs left further down after going back', () {
    final list = [for (final t in ['a', 'b', 'c']) _song(t)];
    final queue = PlayQueue()..replace([...list], [...list]);
    queue.index = 1;
    queue.addToQueue([_song('x')]);
    queue.goTo(0);
    queue.addToQueue([_song('y')]);
    expect(queue.clearQueued(), isTrue);
    expect([for (final t in queue.order) t.title], ['a', 'b', 'c']);
  });

  test('quitting keeps the time heard of the playing song', () async {
    final (player, _, history) = await playing();
    listen(player, 1, 40);
    final file = _historyFile!;
    await history.flush();
    expect(heard(await ListeningHistory.load(file)), closeTo(40, 1));
  });

  test('the same title by two artists at one instant is two plays', () async {
    final (_, _, history) = await playing();
    final at = DateTime.now();
    history.record(_song('Home'), at);
    final other = Track(id: 'saavn:other', title: 'Home', artist: 'Another', origin: TrackOrigin.saavn, uri: 'https://a.invalid/other');
    history.mergeSynced({
      'tracks': {other.id: other.toPortableJson()},
      'plays': [[other.id, at.millisecondsSinceEpoch, 5000]],
    }, local: (_) => null);
    final plays = history.toSync((id) => id)['plays'] as List;
    expect([for (final play in plays) (play as List).first], containsAll(['saavn:Home', 'saavn:other']));
  });

  test('switching smart shuffle on while paused counts as the newer state', () async {
    final (player, _, _) = await playing();
    player.smartShuffleEnabled = true;
    player.similarTo = (_) async => [];
    await player.pause();
    await pumpEventQueue();
    final songs = [_song('a'), _song('b')];
    await player.adoptSession({
      'at': 1000,
      'order': [for (final t in songs) t.toJson()],
      'original': [for (final t in songs) t.id],
      'index': 0,
      'positionMs': 1000,
      'queued': <int>[],
      'shuffle': true,
      'shuffleWanted': true,
      'context': PlayContext.liked.toJson(),
    });
    player.toggleShuffle();
    expect(player.smartShuffle, isTrue);
    expect(player.sessionSnapshot()!['at'] as int, greaterThan(1000));
  });

  test('jumping past a queued song that was moved down keeps it next', () {
    final list = [for (final t in ['a', 'b', 'c', 'd']) _song(t)];
    final queue = PlayQueue()..replace([...list], [...list]);
    queue.index = 0;
    queue.addToQueue([_song('q')]);
    queue.move(1, 2);
    expect([for (final t in queue.order) t.title], ['a', 'b', 'q', 'c', 'd']);
    queue.goTo(queue.keepQueuedAfter(3));
    expect(queue.current!.title, 'c');
    expect([for (final t in queue.waiting) t.title], ['q']);
    // To a queued one: those before it are skipped, those after stay.
    queue.addToQueue([_song('x'), _song('y'), _song('z')]);
    expect([for (final t in queue.order.sublist(queue.index + 1)) t.title], ['q', 'x', 'y', 'z', 'd']);
    queue.goTo(queue.keepQueuedAfter(queue.index + 3));
    expect(queue.current!.title, 'y');
    expect([for (final t in queue.waiting) t.title], ['z']);
  });

  test('a play is one play when its file moves while it plays', () async {
    final (player, _, history) = await playing();
    listen(player, 1, 40);
    final copy = _song('copy');
    player.replaceTrack('saavn:one', copy);
    history.replaceTrack('saavn:one', copy);
    listen(player, 41, 90);
    expect(heard(history), 89);
  });

  test('only what was heard with history on makes a play', () async {
    final (player, settings, history) = await playing();
    int plays() => (history.toSync((id) => id)['plays'] as List).length;
    settings.recordHistory = false;
    listen(player, 1, 29);
    settings.recordHistory = true;
    listen(player, 30, 40);
    expect(plays(), 0);
    listen(player, 41, 70);
    expect(plays(), 1);
  });

  test('titles that only contain each other are different plays', () async {
    final (_, _, history) = await playing();
    final at = DateTime.now();
    history.record(_song('One'), at);
    history.mergeSynced({
      'tracks': {'saavn:Someone': _song('Someone').toPortableJson()},
      'plays': [['saavn:Someone', at.millisecondsSinceEpoch, 5000]],
    }, local: (_) => null);
    expect(history.toSync((id) => id)['plays'], hasLength(2));
  });

}
