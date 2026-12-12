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
    player.findReplacement = (t) async {
      searches++;
      return song(TrackOrigin.audius, 'https://x.invalid/good');
    };
    await player.playOne(original);
    await pumpEventQueue();
    expect(platform.opened.last, 'https://x.invalid/good');
    expect(player.current!.id, original.id);
    expect(player.replacementOrigin, TrackOrigin.audius);
    expect(player.lastError, isNull);
    // Remembered for the session: no second search, the old link isn't tried.
    platform.opened.clear();
    await player.playOne(original);
    expect([searches, platform.opened], [1, ['https://x.invalid/good']]);

    player.findReplacement = (_) async => null;
    await player.playOne(song(TrackOrigin.saavn, 'https://x.invalid/gone-too'));
    await pumpEventQueue();
    expect(player.lastError, isNotNull);
    expect(player.replacementOrigin, isNull);
  });
}
