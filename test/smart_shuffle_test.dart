import 'dart:async';
import 'dart:io';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/play_queue.dart';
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
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
  @override
  Future<void> seek(Duration duration) async {}
}

Track song(Object n) => Track(
  id: 'saavn:$n', title: 'Song $n', artist: 'Band', album: 'Record', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n', duration: const Duration(minutes: 3),
);

List<String> ids(Iterable<Track> t) => [for (final s in t) s.id.substring(6)];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  PlayQueue queue(int n) {
    final songs = [for (var i = 0; i < n; i++) song(i)];
    return PlayQueue()
      ..replace([...songs], songs)
      ..index = 0;
  }

  test('one suggestion after every three songs, and none of the list’s own', () {
    final q = queue(8);
    expect(q.suggest([song(2), song('a'), song('b'), song('c')]), isTrue);
    expect(ids(q.order), ['0', '1', '2', '3', 'a', '4', '5', '6', 'b', '7']);
    // More found later take the places still free.
    expect(q.suggest([song('d')]), isFalse);
    q.removeSuggestions();
    expect(ids(q.order), [for (var i = 0; i < 8; i++) '$i']);
  });

  test('another spacing moves the suggestions still to come', () {
    final q = queue(8)..suggest([song('a'), song('b')]);
    q.respaceSuggestions(1);
    expect(ids(q.order), ['0', '1', 'a', '2', 'b', '3', '4', '5', '6', '7']);
    q.respaceSuggestions(5);
    expect(ids(q.order), ['0', '1', '2', '3', '4', '5', 'a', '6', '7']);
    expect(q.isSuggested(6), isTrue);
  });

  test('a short list still gets one, at its end', () {
    final q = queue(2);
    q.suggest([song('a'), song('b')]);
    expect(ids(q.order), ['0', '1', 'a']);
  });

  test('leaving shuffle from a suggestion goes on where the list was', () {
    final q = queue(8)..suggest([song('a')]);
    q.index = 4;
    q.reorder(shuffle: false);
    expect(ids(q.order), ['0', '1', '2', '3', 'a', '4', '5', '6', '7']);
    expect(q.isSuggested(4), isTrue);
  });

  test('the marks are saved with the queue', () {
    final q = queue(4)..suggest([song('a')]);
    final saved = q.toJson();
    final back = PlayQueue()
      ..restore([...q.order], originalIds: saved['original'] as List, queued: const {}, index: 0, suggested: saved['suggested'] as List);
    expect(back.isSuggested(4), isTrue);
    back.keepSuggestion(back.order[4]);
    expect(back.isSuggested(4), isFalse);
    expect(ids(back.original), ['0', '1', '2', '3', 'a']);
  });

  test('the button has a third state only where and when it can', () async {
    final dir = Directory.systemTemp.createTempSync('arion_smart');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    addTearDown(player.dispose);
    final no = <String>{};
    player.turnedDown = (_) => no;
    player.onTurnedDown = (_, s) => no.add(s);
    var asked = 0;
    player.similarTo = (seed) async => [for (var i = 0; i < 6; i++) song('new${asked++}')];
    final songs = [for (var i = 0; i < 12; i++) song(i)];
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));
    int suggested() => [for (var i = 0; i < player.queue.length; i++) if (player.isSuggested(i)) i].length;
    await player.playQueue(songs, context: PlayContext.playlist('p', 'P'));

    // Not opted in: on and off.
    player.toggleShuffle();
    player.toggleShuffle();
    expect((player.shuffle, player.smartShuffle), (false, false));

    player.smartShuffleEnabled = true;
    player.toggleShuffle();
    expect((player.shuffle, player.smartShuffle), (true, false));
    player.toggleShuffle();
    expect((player.shuffle, player.smartShuffle), (true, true));
    await settle();
    expect(suggested(), greaterThan(0));
    expect(player.smartShuffleSetting, isTrue);
    player.toggleShuffle();
    expect((player.shuffle, player.smartShuffle), (false, false));
    expect(suggested(), 0);
    expect(player.queue.length, 12);

    // The next list follows the setting.
    player.toggleShuffleSetting(smart: true);
    player.toggleShuffleSetting(smart: true);
    await player.playQueue(songs, context: PlayContext.liked);
    await settle();
    expect(player.smartShuffle, isTrue);

    // Turned down: gone, and remembered.
    final at = [for (var i = 0; i < player.queue.length; i++) if (player.isSuggested(i)) i].first;
    final gone = player.trackAt(at);
    await player.turnDown(at);
    expect(player.queue, isNot(contains(gone)));
    expect(no, contains(PlayQueue.nameKey(gone)));

    // Offline there is no third state, and no suggestion stays.
    player.setOfflineMode(true);
    expect((player.shuffle, player.smartShuffle, player.canSmartShuffle), (true, false, false));
    expect(suggested(), 0);
    player.toggleShuffle();
    expect(player.shuffle, isFalse);
    player.toggleShuffle();
    player.toggleShuffle();
    expect((player.shuffle, player.smartShuffle), (false, false));
    player.setOfflineMode(false);

    // Nor on an album.
    await player.playQueue(songs, context: PlayContext.collection(title: 'A', subtitle: '', isAlbum: true, tracks: songs));
    expect(player.canSmartShuffle, isFalse);
  });

  Future<PlayerService> player() async {
    final dir = Directory.systemTemp.createTempSync('arion-smart');
    final user = await UserLibrary.load(directory: dir);
    final p = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    addTearDown(p.dispose);
    return p;
  }

  Map<String, dynamic> session(List<Track> order, int index, List<Track> suggested) => {
        'order': [for (final s in order) s.toJson()],
        'index': index,
        'original': [for (final s in order) if (!suggested.contains(s)) s.id],
        'suggested': [for (final s in suggested) s.id],
        'queued': <int>[],
        'context': PlayContext.liked.toJson(),
        'shuffle': true,
        'smart': true,
        'smartWanted': true,
      };

  test('restoring with smart shuffle off, after the suggestion it takes out', () async {
    final p = await player();
    final a = song('a'), s = song('s'), b = song('b');
    await p.adoptSession(session([a, s, b], 2, [s]));
    expect(ids(p.queue), ['a', 'b']);
    expect(p.current?.id, b.id);
    expect(p.duration, b.duration);
  });

  test('turning down the last song, with nothing after it, takes it out and stops', () async {
    final p = await player()..smartShuffleEnabled = true;
    final a = song('a'), s = song('s');
    await p.adoptSession(session([a, s], 1, [s]));
    await p.turnDown(1);
    expect(ids(p.queue), ['a']);
    expect(p.playing, isFalse);
  });

  test('a Jam started while looking gets nothing mixed in', () async {
    final p = await player()..smartShuffleEnabled = true;
    var jam = false;
    p.inJam = () => jam;
    final answer = Completer<List<Track>>();
    p.similarTo = (_) => answer.future;
    await p.adoptSession(session([song('a'), song('b'), song('c'), song('d')], 0, []));
    await p.next();
    jam = true;
    p.jamChanged();
    answer.complete([song('s')]);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(p.smartShuffle, isFalse);
    expect(ids(p.queue), isNot(contains('s')));
  });

  test('an answer after the player is gone changes nothing', () async {
    final dir = Directory.systemTemp.createTempSync('arion-smart');
    final user = await UserLibrary.load(directory: dir);
    final p = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()))..smartShuffleEnabled = true;
    final answer = Completer<List<Track>>();
    p.similarTo = (_) => answer.future;
    await p.adoptSession(session([song('a'), song('b'), song('c'), song('d')], 0, []));
    await p.next();
    p.dispose();
    answer.complete([song('s')]);
    await Future<void>.delayed(const Duration(milliseconds: 30));
  });

  test('a suggestion left after smart shuffle is off does not come round again', () {
    for (final off in [(PlayQueue q) => q.removeSuggestions(), (PlayQueue q) => q.reorder(shuffle: false)]) {
      final q = queue(4)..suggest([song('s')]);
      q.index = 4;
      off(q);
      expect(q.current?.id, 'saavn:s');
      q.goTo(0);
      expect(ids(q.order), ['0', '1', '2', '3']);
    }
  });

  test('clearing what’s up next doesn’t bring a left-over suggestion back', () {
    final q = queue(8)..suggest([song('s')]);
    q.index = 4;
    q.removeSuggestions();
    q.clearUpNext();
    q.goTo(0);
    expect(ids(q.order), isNot(contains('s')));
  });
}
