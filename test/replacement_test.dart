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
  _Source(this.origin, this.songs);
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
  Future<List<OnlineResult>> search(String query) async => [
    for (final s in songs) OnlineResult(title: s.title, subtitle: s.artist, kind: ResultKind.track, track: s),
  ];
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
