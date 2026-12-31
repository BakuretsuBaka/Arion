import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:arion/core/play_queue.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

Track song(String id) => Track(
      id: 'saavn:$id',
      title: id,
      artist: 'A',
      album: 'B',
      origin: TrackOrigin.saavn,
      uri: 'https://audio.example.invalid/$id.mp4',
    );

List<String> ids(Iterable<Track> tracks) => [for (final t in tracks) t.title];

/// A native player that opens everything instantly.
class _QuietPlayer extends PlatformPlayer {
  _QuietPlayer() : super(configuration: const PlayerConfiguration());

  Media? opened;
  Duration? sought;

  @override
  Future<void> stop() async => playingController.add(false);

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opened = playable as Media;
    sought = null;
    playingController.add(play);
  }

  @override
  Future<void> seek(Duration duration) async => sought = duration;

  void finish() => completedController.add(true);
}

void main() {
  group('PlayQueue', () {
    PlayQueue started(List<String> names, {int at = 0}) {
      final tracks = [for (final n in names) song(n)];
      return PlayQueue()
        ..replace([...tracks], tracks)
        ..index = at;
    }

    test('"Add to queue" goes after earlier additions, "Play next" first', () {
      final q = started(['a', 'b', 'c']);
      q.addToQueue([song('x')]);
      q.addToQueue([song('y')]);
      q.addToQueue([song('z')], next: true);
      expect(ids(q.order), ['a', 'z', 'x', 'y', 'b', 'c']);
      expect(q.queuedCount, 3);
      expect(ids(q.upNext), ['z', 'x', 'y', 'b', 'c']);
    });

    test('removing and moving keep the current song current', () {
      final q = started(['a', 'b', 'c', 'd', 'e'], at: 2);
      expect(q.removeAt(2), isFalse); // the current song stays
      expect(q.removeAt(0), isTrue);
      expect(q.current!.title, 'c');
      expect(q.index, 1);
      expect(ids(q.original), ['b', 'c', 'd', 'e']);
      q.move(3, 0); // e to the top
      expect(ids(q.order), ['e', 'b', 'c', 'd']);
      expect(q.current!.title, 'c');
      q.move(2, 3); // the current song itself
      expect(ids(q.order), ['e', 'b', 'd', 'c']);
      expect(q.index, 3);
    });

    test('clearing', () {
      final q = started(['a', 'b', 'c'])..addToQueue([song('x'), song('y')]);
      final copy = started(['a', 'b', 'c'])..addToQueue([song('x'), song('y')]);
      expect(q.clearQueued(), isTrue);
      expect(ids(q.order), ['a', 'b', 'c']);
      expect(copy.clearUpNext(), isTrue);
      expect(ids(copy.order), ['a', 'x', 'y']);
      expect(ids(copy.original), ['a']);
    });

    test('shuffle keeps added songs next; unshuffle restores the album order', () {
      final q = started(['a', 'b', 'c', 'd', 'e', 'f'], at: 2)..addToQueue([song('x')]);
      q.reorder(shuffle: true, random: Random(1));
      expect(q.current!.title, 'c');
      expect(q.index, 0);
      expect(q.order[1].title, 'x');
      expect(ids(q.order.skip(2)).toSet(), {'a', 'b', 'd', 'e', 'f'});
      q.reorder(shuffle: false);
      expect(ids(q.order), ['a', 'b', 'c', 'x', 'd', 'e', 'f']);
      expect(q.current!.title, 'c');
    });

    test('an added song with album songs before it survives shuffling', () {
      // Added during b, then back to a: b now comes before it.
      PlayQueue back() => started(['a', 'b', 'c'], at: 1)
        ..addToQueue([song('x')])
        ..index = 0;
      expect(ids(back().order), ['a', 'b', 'x', 'c']);
      final shuffled = back()..reorder(shuffle: true, random: Random(1));
      expect(ids(shuffled.order.take(2)), ['a', 'x']);
      expect(ids(shuffled.order.skip(2)).toSet(), {'b', 'c'});
      expect(shuffled.queuedCount, 1);
    });

    test('next playable song, with and without wrapping', () {
      final q = started(['a', 'b', 'c'], at: 1);
      bool notA(Track t) => t.title != 'a';
      expect(q.nextPlayable(notA, wrap: false), 2);
      q.index = 2;
      expect(q.nextPlayable(notA, wrap: false), isNull);
      expect(q.nextPlayable(notA, wrap: true), 1);
    });

    test('saves and restores', () {
      final q = started(['a', 'b'])..addToQueue([song('x')]);
      final j = q.toJson();
      final r = PlayQueue()
        ..restore(
          [...j['order'] as List<Track>],
          originalIds: j['original'] as List<Object?>,
          queued: {...j['queued'] as List<int>},
          index: 0,
        );
      expect(ids(r.order), ['a', 'x', 'b']);
      expect(ids(r.original), ['a', 'b']);
      expect(r.queuedCount, 1);
    });
  });

  group('PlayerService queue', () {
    late Directory dir;
    late UserLibrary user;
    late PlayerService player;
    late _QuietPlayer engine;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('arion_queue');
      user = await UserLibrary.load(directory: dir);
      engine = _QuietPlayer();
      player = PlayerService(
        user,
        StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()),
        player: Player(platformPlayer: engine),
      );
    });
    tearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });

    const checkpoint = Duration(seconds: 72);

    Future<void> restorePausedSong() async {
      final session = File('${dir.path}/queue.json');
      await session.writeAsString(jsonEncode({
        'order': [song('saved').toJson()],
        'index': 0,
        'positionMs': checkpoint.inMilliseconds,
      }));
      player.sessionFile = session;
      await player.restoreSession();
      player.sessionFile = null;
      expect(player.position, checkpoint);
    }

    test('a tapped song starts at zero even when it uses the restored queue index', () async {
      await restorePausedSong();
      await player.playOne(song('new selection'));
      expect(player.current?.title, 'new selection');
      expect(engine.opened?.start, isNull);
      expect(engine.sought, isNull);
    });

    test('tapping the restored queue row starts the song over', () async {
      await restorePausedSong();
      await player.jumpTo(0);
      expect(engine.opened?.start, isNull);
      expect(engine.sought, isNull);
    });

    test('the Play control still resumes a restored session', () async {
      await restorePausedSong();
      await player.toggle();
      expect(engine.opened?.start, checkpoint);
      expect(engine.sought, checkpoint);
    });

    test('a tapped podcast uses its own progress over the previous session position', () async {
      final podcasts = await PodcastLibrary.load(dir);
      addTearDown(podcasts.dispose);
      final episode = song('episode').copyWith(
        id: 'pod:episode',
        origin: TrackOrigin.podcast,
        duration: const Duration(minutes: 20),
      );
      const progress = Duration(minutes: 4);
      podcasts.report(episode, progress, episode.duration!);
      player.podcasts = podcasts;

      await restorePausedSong();
      await player.playOne(episode);
      expect(engine.opened?.start, progress);
      expect(engine.sought, progress);
      await podcasts.flush();
    });

    test('playing in order keeps your shuffle setting', () async {
      final songs = [for (final n in ['a', 'b', 'c', 'd']) song(n)];
      await player.playQueue(songs, start: 0);
      player.toggleShuffle();
      await player.playQueue(songs, shuffled: false);
      expect(player.shuffle, isFalse);
      expect(ids(player.queue), ['a', 'b', 'c', 'd']);
      await player.playQueue(songs);
      expect(player.shuffle, isTrue);

      // An album shuffled on its own page doesn't change the setting.
      player.toggleShuffleSetting();
      await player.playQueue(songs, shuffled: true);
      expect(player.shuffleSetting, isFalse);
      await player.playQueue(songs);
      expect(player.shuffle, isFalse);
    });

    test('a song on its own ends paused at its start, unless repeating', () async {
      final quiet = _QuietPlayer();
      final lone = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: quiet));
      addTearDown(lone.dispose);
      await lone.playQueue([song('a')]);
      lone.position = const Duration(seconds: 90);
      quiet.finish();
      await pumpEventQueue();
      expect([lone.current!.title, lone.playing, lone.position], ['a', false, Duration.zero]);
      await lone.toggle();
      await pumpEventQueue();
      expect(lone.playing, isTrue);
    });

    test('songs added to the queue stay when you play or jump to another song', () async {
      await player.playQueue([for (final n in ['a', 'b', 'c']) song(n)], shuffled: false);
      player.addToQueue(song('x'));
      player.addToQueue(song('y'));
      // Another song somewhere else: the added ones come next, then its list.
      await player.playQueue([for (final n in ['d', 'e', 'f']) song(n)], start: 1, shuffled: false);
      expect(player.current!.title, 'e');
      expect(ids(player.queue), ['d', 'e', 'x', 'y', 'f']);
      expect(player.queuedCount, 2);
      // Also with shuffle on, in the order they were added.
      await player.playQueue([for (final n in ['g', 'h', 'i']) song(n)], start: 0, shuffled: true);
      expect(ids(player.upNext).take(2).toList(), ['x', 'y']);
      // Jumping past them in the queue keeps them next.
      await player.playQueue([for (final n in ['a', 'b', 'c']) song(n)], start: 0, shuffled: false);
      expect(ids(player.queue), ['a', 'x', 'y', 'b', 'c']);
      await player.jumpTo(3);
      expect(player.current!.title, 'b');
      expect(ids(player.queue), ['a', 'b', 'x', 'y', 'c']);
      expect(player.queuedCount, 2);
      // One that was played is not carried along again.
      await player.next();
      expect(player.current!.title, 'x');
      await player.playQueue([song('d')]);
      expect(ids(player.queue), ['d', 'y']);
    });

    test('a song added to the queue plays once, also on repeat', () async {
      await player.playQueue([for (final n in ['a', 'b']) song(n)], shuffled: false);
      player.addToQueue(song('x'));
      player.repeat = LoopMode.all;
      await player.next();
      expect(player.current!.title, 'x');
      await player.next();
      expect(player.current!.title, 'b');
      expect(ids(player.queue), ['a', 'b']);
      await player.next();
      await player.next();
      expect(player.current!.title, 'b');
      // Going back from one drops it too.
      player.addToQueue(song('y'));
      await player.next();
      await player.previous();
      expect(player.current!.title, 'b');
      expect(ids(player.queue), ['a', 'b']);
    });

    test('a played addition stays gone after a restart', () async {
      final session = File('${dir.path}/queue.json');
      player.sessionFile = session;
      await player.playQueue([for (final n in ['a', 'b']) song(n)], shuffled: false);
      player.addToQueue(song('x'));
      await player.next();
      await player.flushSession(); // saved with x playing
      await player.next();
      await player.flushSession();
      player.sessionFile = null;
      final again = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _QuietPlayer()));
      addTearDown(again.dispose);
      again.sessionFile = session;
      await again.restoreSession();
      again.sessionFile = null;
      expect(ids(again.queue), ['a', 'b']);
      expect(again.current!.title, 'b');
    });

    test('the recap is never saved over your queue', () async {
      final session = File('${dir.path}/queue.json');
      player.sessionFile = session;
      await player.playQueue([for (final n in ['a', 'b']) song(n)], shuffled: false);
      await player.preview(song('recap'));
      await player.flushSession(); // quitting with the recap open
      player.sessionFile = null;
      final saved = jsonDecode(await session.readAsString()) as Map;
      expect([for (final t in saved['order'] as List) (t as Map)['title']], ['a', 'b']);
    });

    test('a song chosen as the recap closes is the one that stays', () async {
      await player.playQueue([for (final n in ['a', 'b']) song(n)], shuffled: false);
      await player.preview(song('recap'));
      final closing = player.endPreview();
      final chosen = player.playOne(song('chosen'));
      await Future.wait([closing, chosen]);
      expect(ids(player.queue), ['chosen']);
      expect(player.previewing, isFalse);
    });

    test('a recap song that cannot play leaves your music yours', () async {
      await player.playQueue([song('a')]);
      await player.preview(Track(id: 'saavn:none', title: 'none', artist: 'x', origin: TrackOrigin.saavn));
      expect(player.previewing, isFalse);
      expect(player.current!.title, 'a');
    });

    test('a blocked preview leaves ordinary music and its session intact', () async {
      await player.playQueue([song('a'), song('b')]);
      await pumpEventQueue();
      player.position = const Duration(seconds: 12);
      user.setBlocked('Blocked', true);
      final blocked = song('blocked').copyWith(artist: 'Blocked');
      final before = player.sessionSnapshot();
      await player.preview(blocked);
      expect(player.previewing, isFalse);
      expect(player.previewAudio, isFalse);
      expect(player.current!.title, 'a');
      expect(player.sessionSnapshot()!['order'], before!['order']);
      expect(player.position, const Duration(seconds: 12));
      expect(player.playing, isTrue);
      await player.endPreview();
      expect(player.position, const Duration(seconds: 12));

      await player.preview(song('recap'));
      await player.preview(blocked);
      expect(player.previewing, isTrue);
      expect(player.current!.title, 'recap');
      await player.endPreview();
      expect(player.current!.title, 'a');
    });

    test('skipping to a later song in the queue drops the ones before it', () async {
      await player.playQueue([for (final n in ['a', 'b']) song(n)], shuffled: false);
      player.addAllToQueue([song('x'), song('y'), song('z')]);
      await player.jumpTo(2);
      expect(player.current!.title, 'y');
      expect(ids(player.queue), ['a', 'y', 'z', 'b']);
      expect(player.queuedCount, 1);
    });

    test('shuffling on a queued copy keeps the album\'s own', () {
      final songs = [for (final n in ['a', 'b', 'c']) song(n)];
      final q = PlayQueue()
        ..replace([...songs], songs)
        ..index = 0;
      q.addToQueue([song('b')]);
      q.goTo(1);
      q.reorder(shuffle: true, random: Random(1));
      expect(ids(q.upNext).toSet(), {'a', 'b', 'c'});
    });

    test('queue buttons', () async {
      await player.playQueue([for (final n in ['a', 'b', 'c', 'd']) song(n)], shuffled: false);
      expect(player.current!.title, 'a');
      player.addToQueue(song('x'));
      player.addToQueue(song('y'));
      player.addToQueue(song('z'), next: true);
      expect(ids(player.queue), ['a', 'z', 'x', 'y', 'b', 'c', 'd']);
      expect(player.queuedCount, 3);
      player.move(6, 1);
      expect(ids(player.queue), ['a', 'd', 'z', 'x', 'y', 'b', 'c']);
      player.removeAt(5);
      expect(ids(player.queue), ['a', 'd', 'z', 'x', 'y', 'c']);
      player.clearQueued();
      // Also those behind d, which isn't "added".
      expect(ids(player.queue), ['a', 'd', 'c']);
      await player.next();
      expect(player.current!.title, 'd');
      player.toggleShuffle();
      player.toggleShuffle();
      // Album order back (b was removed).
      expect(ids(player.queue), ['a', 'c', 'd']);
      expect(player.current!.title, 'd');
      await player.jumpTo(0);
      player.addToQueue(song('q'));
      expect(ids(player.queue), ['a', 'q', 'c', 'd']);
      player.clearUpNext();
      expect(ids(player.queue), ['a', 'q']);
    });
  });
}
