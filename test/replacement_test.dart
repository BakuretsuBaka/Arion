import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/replacement.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/material.dart' show IconData, Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

Track song(TrackOrigin origin, String url, {String title = 'Night Drive', String artist = 'The Owls', int seconds = 200}) =>
    Track(id: '${origin.name}:$url', title: title, artist: artist, origin: origin, uri: url, duration: Duration(seconds: seconds));

class _Source extends OnlineSource {
  _Source(this.origin, this.songs, {this.delay = Duration.zero});
  final Duration delay;
  final TrackOrigin origin;
  final List<Track> songs;
  @override
  String get id => origin.name;
  @override
  String get name => origin.label;
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async {
    await Future<void>.delayed(delay);
    return [for (final s in songs) OnlineResult(title: s.title, subtitle: s.artist, kind: ResultKind.track, track: s)];
  }
}

/// Opens everything except addresses with "gone" in them.
class _Player extends PlatformPlayer {
  _Player() : super(configuration: const PlayerConfiguration());
  final opened = <String>[];
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    final url = (playable as Media).uri;
    opened.add(url);
    if (url.contains('unreadable')) throw StateError('Invalid data found when opening media');
    if (url.contains('gone')) throw StateError('404');
    playingController.add(play);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only the same recording counts', () async {
    final wanted = song(TrackOrigin.saavn, 'https://x.invalid/gone', artist: 'The Owls, Guest');
    Future<Track?> find(List<Track> found) => findReplacement(wanted, [_Source(TrackOrigin.audius, found)]);
    final good = song(TrackOrigin.audius, 'https://x.invalid/good', seconds: 203);
    expect(await find([good]), same(good));
    expect(await find([song(TrackOrigin.audius, 'https://x.invalid/a', title: 'Night Drive (Remix)')]), isNull);
    expect(await find([song(TrackOrigin.audius, 'https://x.invalid/b', artist: 'Other Band')]), isNull);
    expect(await find([song(TrackOrigin.audius, 'https://x.invalid/c', seconds: 260)]), isNull);
    // Its own source already failed.
    expect(await findReplacement(wanted, [_Source(TrackOrigin.saavn, [good])]), isNull);
  });

  test('a preview with the right name does not end the search', () async {
    final wanted = song(TrackOrigin.youtube, 'https://x.invalid/gone', seconds: 235);
    final preview = song(TrackOrigin.soundcloud, 'https://x.invalid/preview', seconds: 30);
    final full = song(TrackOrigin.musify, 'https://x.invalid/full', seconds: 234);
    expect(await findReplacement(wanted, [_Source(TrackOrigin.soundcloud, [preview]), _Source(TrackOrigin.musify, [full])]), same(full));
    // Among one source's results too.
    expect(await findReplacement(wanted, [_Source(TrackOrigin.musify, [preview, full])]), same(full));
  });

  test('slow sources do not use up the time of the others', () async {
    final wanted = song(TrackOrigin.youtube, 'https://x.invalid/gone');
    final good = song(TrackOrigin.musify, 'https://x.invalid/good');
    const slow = Duration(milliseconds: 600);
    final watch = Stopwatch()..start();
    final found = await findReplacement(wanted, [
      _Source(TrackOrigin.saavn, const [], delay: slow),
      _Source(TrackOrigin.audius, const [], delay: slow),
      _Source(TrackOrigin.archive, const [], delay: slow),
      _Source(TrackOrigin.musify, [good]),
    ]);
    expect(found, same(good));
    // The one that has it isn't kept waiting by the slow ones.
    expect(watch.elapsed, lessThan(slow));
  });

  test('a match without a length is only taken when there is no better one', () async {
    final wanted = song(TrackOrigin.youtube, 'https://x.invalid/gone');
    final unknown = Track(id: 'bandcamp:u', title: 'Night Drive', artist: 'The Owls', origin: TrackOrigin.bandcamp, uri: 'https://x.invalid/unknown');
    final good = song(TrackOrigin.musify, 'https://x.invalid/good');
    final slowGood = _Source(TrackOrigin.musify, [good], delay: const Duration(milliseconds: 100));
    expect(await findReplacement(wanted, [_Source(TrackOrigin.bandcamp, [unknown]), slowGood]), same(good));
    expect(await findReplacement(wanted, [_Source(TrackOrigin.bandcamp, [unknown]), _Source(TrackOrigin.musify, const [])]), same(unknown));
    expect(await findReplacement(wanted, const []), isNull);
  });

  test('retains extra confident results after distinct sources', () async {
    final wanted = song(TrackOrigin.youtube, 'https://x.invalid/gone');
    final first = song(TrackOrigin.musify, 'https://x.invalid/first');
    final second = song(TrackOrigin.musify, 'https://x.invalid/second');
    final otherSource = song(TrackOrigin.audius, 'https://x.invalid/other');
    final matches = await findReplacements(wanted, [
      _Source(TrackOrigin.musify, [first, second]),
      _Source(TrackOrigin.audius, [otherSource], delay: const Duration(milliseconds: 20)),
    ]).toList();
    expect(matches, [first, otherSource, second]);
  });

  test('a song that fails plays from elsewhere and stays itself', () async {
    final dir = await Directory.systemTemp.createTemp('arion_replace');
    final user = await UserLibrary.load(directory: dir);
    final platform = _Player();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: platform));
    addTearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    final original = song(TrackOrigin.saavn, 'https://x.invalid/gone');
    var searches = 0;
    player.findReplacements = (t) async* {
      searches++;
      yield song(TrackOrigin.musify, 'https://x.invalid/gone-first');
      yield song(TrackOrigin.audius, 'https://x.invalid/good');
    };
    await player.playOne(original);
    await pumpEventQueue();
    expect(platform.opened, [
      'https://x.invalid/gone',
      'https://x.invalid/gone-first',
      'https://x.invalid/good',
    ]);
    expect(player.current!.id, original.id);
    expect(player.replacementOrigin, TrackOrigin.audius);
    expect(player.lastError, isNull);
    // Remembered for the session: no second search, the old link isn't tried.
    platform.opened.clear();
    await player.playOne(original);
    expect([searches, platform.opened], [1, ['https://x.invalid/good']]);

    player.findReplacements = (_) => const Stream.empty();
    await player.playOne(song(TrackOrigin.saavn, 'https://x.invalid/gone-too'));
    await pumpEventQueue();
    expect(player.lastError, isNotNull);
    expect(player.replacementOrigin, isNull);
  });

  test('an unreadable managed download plays online and is replaced only after repair', () async {
    final dir = await Directory.systemTemp.createTemp('arion_repair');
    final user = await UserLibrary.load(directory: dir);
    final platform = _Player();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: platform));
    addTearDown(() async {
      player.dispose();
      await user.flush();
      user.dispose();
      await dir.delete(recursive: true);
    });
    final original = song(TrackOrigin.saavn, 'https://x.invalid/good').copyWith(album: 'The Album');
    final alternateId = song(TrackOrigin.audius, 'https://x.invalid/good-too').copyWith(album: original.album);
    final old = File('${dir.path}/unreadable.mp3')..writeAsStringSync('bad');
    user.like(original);
    user.like(alternateId);
    user.markDownloaded(original, old.path);
    final repairs = <String>[];
    player.onUnreadableDownload = (t) => repairs.add(t.id);

    await player.playOne(user.resolve(original));
    expect(platform.opened, [old.path, original.uri]);
    expect(player.current?.id, original.id);
    expect(repairs, [original.id]);
    expect(user.downloadedPath(original), isNull);
    expect(user.downloadedPath(alternateId), isNull);
    expect(old.existsSync(), isTrue);

    await user.flush();
    final reopened = await UserLibrary.load(directory: dir);
    expect(reopened.downloadedPath(original), isNull);
    reopened.dispose();
    final repaired = File('${dir.path}/repaired.mp3')..writeAsStringSync('good');
    user.markDownloaded(original, repaired.path);
    expect(user.downloadedPath(original), repaired.path);
    expect(user.downloadedPath(alternateId), repaired.path);
  });

  test('radio playback tries alternate addresses under the station ID', () async {
    final dir = await Directory.systemTemp.createTemp('arion_radio_recovery');
    final user = await UserLibrary.load(directory: dir);
    final platform = _Player();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: platform));
    addTearDown(() async {
      player.dispose();
      await user.flush();
      user.dispose();
      await dir.delete(recursive: true);
    });
    final station = song(TrackOrigin.radio, 'https://x.invalid/gone-primary');
    player.findRadioAlternatives = (track) async* {
      yield track.copyWith(uri: 'https://x.invalid/gone-secondary');
      yield track.copyWith(uri: 'https://x.invalid/fresh-station');
    };
    await player.playOne(station);
    expect(platform.opened, [station.uri, 'https://x.invalid/gone-secondary', 'https://x.invalid/fresh-station']);
    expect(player.current?.id, station.id);
    expect(player.lastError, isNull);
  });
}
