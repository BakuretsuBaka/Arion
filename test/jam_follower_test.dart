import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/jam_follower.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _Own extends ChangeNotifier implements JamPlayer {
  Track? song;
  final log = <String>[];
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  Track? get current => song;
  @override
  Future<void> playQueue(List<Track> tracks) async {
    song = tracks.first;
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

}
