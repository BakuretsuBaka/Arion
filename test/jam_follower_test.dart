import 'dart:async';

import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/jam_follower.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _Own extends ChangeNotifier implements JamPlayer {
  @override
  String? liveTitle;
  Track? song;
  final log = <String>[];
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  Track? get current => song;
  double? rate;
  bool sleepAfterSong = false;
  @override
  Future<void> followJam(double? rate) async => this.rate = rate;
  @override
  bool takeSleep() {
    final was = sleepAfterSong;
    sleepAfterSong = false;
    return was;
  }

  /// Holds opening a song until released.
  Completer<void>? gate;
  bool? lastAlone;

  /// What the listener's own player ends up with instead, if they started
  /// something themselves meanwhile.
  Track? takeover;
  @override
  Future<void> playQueue(List<Track> tracks, {bool alone = false}) async {
    lastAlone = alone;
    await gate?.future;
    song = takeover ?? tracks.first;
    playing = true;
    position = Duration.zero;
    log.add('open ${song!.title}');
    notifyListeners();
  }

  @override
  Future<void> seek(Duration to) async {
    position = to;
    log.add('seek ${to.inSeconds}');
  }

  @override
  Future<void> pause() async {
    playing = false;
    log.add('pause');
    notifyListeners();
  }

  @override
  Future<void> play() async {
    playing = true;
    log.add('play');
    notifyListeners();
  }

  /// The listener, not the follower.
  void listenerPauses() {
    playing = false;
    notifyListeners();
  }

  void listenerPlays() {
    playing = true;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  JamTrack jt(String id, {int ms = 200000, bool file = false}) => JamTrack(id: id, title: id, artist: 'Band', durationMs: ms, file: file);
  Track own(JamTrack t) => Track(id: 'mine:${t.id}', title: t.title, artist: t.artist, origin: TrackOrigin.youtube, uri: 'https://a.invalid/${t.id}');

  test('plays the host’s song at the host’s place, keeps in step and follows its pauses and skips', () async {
    var now = DateTime(2026, 12, 19, 12);
    final player = _Own();
    final missing = <String>[];
    final follower = JamFollower(
      player: player,
      resolve: (t) async => t.id == 'gone' || t.file ? null : own(t),
      onUnavailable: (t) => missing.add(t.id),
      clock: () => now,
    );
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    void later(int ms) => now = now.add(Duration(milliseconds: ms));

    follower.start();
    follower.onHost(now: jt('a'), playing: true, positionMs: 42000);
    await settle();
    expect(player.log, ['open a', 'seek 42']);
    expect(player.playing, isTrue);

    // Small differences are left alone; a big one is corrected.
    later(5000);
    player.position = const Duration(seconds: 47, milliseconds: 400);
    follower.onPosition(id: 'a', playing: true, positionMs: 47000);
    await settle();
    expect(player.log.last, 'seek 42');
    player.position = const Duration(seconds: 20);
    later(3000);
    follower.onPosition(id: 'a', playing: true, positionMs: 50000);
    await settle();
    expect(player.log.last, 'seek 50');

    // The host pauses and resumes.
    follower.onHost(now: jt('a'), playing: false, positionMs: 53000);
    await settle();
    expect(player.playing, isFalse);
    follower.onHost(now: jt('a'), playing: true, positionMs: 53000);
    await settle();
    expect(player.playing, isTrue);

    // A new song starts from the host's place in it.
    follower.onHost(now: jt('b'), playing: true, positionMs: 1000);
    await settle();
    expect(player.song!.id, 'mine:b');
    expect(player.log.sublist(player.log.length - 2), ['open b', 'seek 1']);

    // A song this device can't find: told once, silent, and it comes back with the next one.
    follower.onHost(now: jt('gone'), playing: true, positionMs: 0);
    follower.onHost(now: jt('gone'), playing: true, positionMs: 3000);
    await settle();
    expect(missing, ['gone']);
    expect(player.playing, isFalse);
    follower.onHost(now: jt('c'), playing: true, positionMs: 0);
    await settle();
    expect(player.song!.id, 'mine:c');
    // The host's own files can't be played here.
    follower.onHost(now: jt('f', file: true), playing: true, positionMs: 0);
    await settle();
    expect(missing, ['gone', 'f']);

    await follower.stop();
  });

  test('pausing here is only for this device, and playing again catches up with the host', () async {
    var now = DateTime(2026, 12, 19, 12);
    final player = _Own();
    final follower = JamFollower(player: player, resolve: (t) async => own(t), clock: () => now);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    void later(int ms) => now = now.add(Duration(milliseconds: ms));

    follower.start();
    follower.onHost(now: jt('a'), playing: true, positionMs: 10000);
    await settle();
    later(JamFollower.settle.inMilliseconds + 100);

    player.listenerPauses();
    expect(follower.pausedForSelf, isTrue);
    // The host goes on, even to another song; this device stays silent.
    later(30000);
    follower.onPosition(id: 'a', playing: true, positionMs: 40000);
    await settle();
    expect(player.playing, isFalse);
    follower.onHost(now: jt('b'), playing: true, positionMs: 5000);
    await settle();
    expect(player.playing, isFalse);
    expect(player.song!.id, 'mine:a');

    // Playing again joins what is on now, at its place.
    later(2000);
    player.listenerPlays();
    await settle();
    expect(follower.pausedForSelf, isFalse);
    expect(player.song!.id, 'mine:b');
    expect(player.log.last, 'seek 7');

    // A song ending a little before the host's next one isn't taken for a pause.
    later(JamFollower.settle.inMilliseconds + 100);
    player.position = const Duration(seconds: 199);
    player.listenerPauses();
    expect(follower.pausedForSelf, isFalse);
    await follower.stop();
  });


  test('a slow lookup is not started again by the host’s position updates, and starts at the latest place', () async {
    var now = DateTime(2026, 12, 19, 12);
    final player = _Own();
    final lookups = <String>[];
    final done = Completer<Track?>();
    final follower = JamFollower(
      player: player,
      resolve: (t) {
        lookups.add(t.id);
        return done.future;
      },
      clock: () => now,
    );
    follower.start();
    follower.onHost(now: jt('a'), playing: true, positionMs: 10000);
    for (var i = 1; i <= 3; i++) {
      now = now.add(const Duration(seconds: 3));
      follower.onPosition(id: 'a', playing: true, positionMs: 10000 + 3000 * i);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(lookups, ['a']);
    done.complete(own(jt('a')));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(player.song!.id, 'mine:a');
    // Nine seconds on, so 19: from the latest place, not the first one heard.
    expect(player.log, ['open a', 'seek 19']);
    // Opened songs are played alone, whatever is queued on this device.
    expect(player.lastAlone, isTrue);
    await follower.stop();
  });

  test('leaving while a song is still opening keeps it silent, and does not touch what is played afterwards', () async {
    final player = _Own()..gate = Completer<void>();
    final follower = JamFollower(player: player, resolve: (t) async => own(t));
    follower.start();
    follower.onHost(now: jt('a'), playing: true, positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // Not playing yet: it is still opening.
    expect(player.playing, isFalse);
    await follower.stop();
    player.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(player.playing, isFalse);
    expect(player.log, ['open a', 'pause']);

    // Something the listener started themselves meanwhile is left alone.
    final other = _Own()..gate = Completer<void>();
    final f2 = JamFollower(player: other, resolve: (t) async => own(t));
    f2.start();
    f2.onHost(now: jt('b'), playing: true, positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await f2.stop();
    other.takeover = Track(id: 'own:song', title: 'Mine', artist: 'Me', origin: TrackOrigin.local, uri: '/a.mp3');
    other.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(other.log.contains('pause'), isFalse);
  });

  test('a song not found here is not searched for on every update of the host’s place', () async {
    var now = DateTime(2026, 12, 20, 12);
    final player = _Own();
    var lookups = 0;
    final missing = <String>[];
    final follower = JamFollower(
      player: player,
      resolve: (t) async {
        lookups++;
        return t.id == 'gone' ? null : own(t);
      },
      onUnavailable: (t) => missing.add(t.id),
      clock: () => now,
    );
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

    follower.start();
    follower.onHost(now: jt('gone'), playing: true, positionMs: 0);
    await settle();
    // The host reports its place every few seconds for the whole song.
    for (var i = 1; i <= 20; i++) {
      now = now.add(const Duration(seconds: 3));
      follower.onPosition(id: 'gone', playing: true, positionMs: i * 3000);
      await settle();
    }
    expect(lookups, 2, reason: 'once at first, once more after the first wait');
    expect(missing, ['gone']);
    // The second wait is twice as long: not yet 60 s after the second search.
    now = now.add(const Duration(seconds: 20));
    follower.onPosition(id: 'gone', playing: true, positionMs: 80000);
    await settle();
    expect(lookups, 2);
    now = now.add(const Duration(seconds: 20));
    follower.onPosition(id: 'gone', playing: true, positionMs: 110000);
    await settle();
    expect(lookups, 3);
    // Another song is looked for at once.
    follower.onHost(now: jt('next'), playing: true, positionMs: 0);
    await settle();
    expect(player.song!.id, 'mine:next');
    expect(lookups, 4);
    await follower.stop();
  });

  test('a seek while the host is paused moves this device too', () async {
    final player = _Own();
    final follower = JamFollower(player: player, resolve: (t) async => own(t), clock: () => DateTime(2026, 12, 19, 12));
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    follower.start();
    follower.onHost(now: jt('a'), playing: false, positionMs: 10000);
    await settle();
    follower.onPosition(id: 'a', playing: false, positionMs: 90000);
    await settle();
    expect(player.playing, isFalse);
    expect(player.position, const Duration(seconds: 90));
    follower.stop();
  });

  test('a host at another speed is followed at that speed', () async {
    var now = DateTime(2026, 12, 19, 12);
    final player = _Own();
    final follower = JamFollower(player: player, resolve: (t) async => own(t), clock: () => now);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    follower.start();
    expect(player.rate, 1);
    follower.onHost(now: jt('a'), playing: true, positionMs: 10000, rate: 1.5);
    await settle();
    expect(player.rate, 1.5);
    // Ten seconds later the host is fifteen further, and so is this device.
    now = now.add(const Duration(seconds: 10));
    player.position = const Duration(seconds: 25);
    final before = player.log.length;
    follower.onPosition(id: 'a', playing: true, positionMs: 25000, rate: 1.5);
    await settle();
    expect(player.log.length, before);
    // Back to its own speed once it stops following.
    await follower.stop();
    expect(player.rate, isNull);
  });

  test('a sleep timer for the end of the song silences this device when the host moves on', () async {
    final player = _Own();
    final follower = JamFollower(player: player, resolve: (t) async => own(t), clock: () => DateTime(2026, 12, 19, 12));
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    follower.start();
    follower.onHost(now: jt('a'), playing: true, positionMs: 0);
    await settle();
    player.sleepAfterSong = true;
    follower.onHost(now: jt('b'), playing: true, positionMs: 0);
    await settle();
    expect([player.playing, player.song!.id, player.sleepAfterSong, follower.pausedForSelf], [false, 'mine:a', false, true]);
    await follower.stop();
  });

  test('the sleep timer also stops at the end of a song the host repeats', () async {
    var now = DateTime(2026, 12, 19, 12);
    final player = _Own();
    final follower = JamFollower(player: player, resolve: (t) async => own(t), clock: () => now);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    follower.start();
    follower.onHost(now: jt('a'), playing: true, positionMs: 150000);
    await settle();
    player.sleepAfterSong = true;
    // Back within the song is no new turn of it.
    follower.onPosition(id: 'a', playing: true, positionMs: 2000);
    await settle();
    expect(player.sleepAfterSong, isTrue);
    follower.onPosition(id: 'a', playing: true, positionMs: 196000);
    await settle();
    now = now.add(const Duration(seconds: 6));
    follower.onPosition(id: 'a', playing: true, positionMs: 2000);
    await settle();
    expect([player.sleepAfterSong, player.playing, follower.pausedForSelf], [false, false, true]);
    await follower.stop();
  });
}
