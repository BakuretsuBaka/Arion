import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
  void length(Duration d) => durationController.add(d);
}

Track _song(String id, {Duration? duration}) =>
    Track(id: id, title: id, artist: 'A', album: 'B', origin: TrackOrigin.link, uri: 'https://x.invalid/$id.mp3', duration: duration);

void main() {
  test('what the player learns about a song\'s length is kept with the song', () async {
    final dir = await Directory.systemTemp.createTemp('arion_learn');
    addTearDown(() => dir.delete(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine))
      ..onDurationKnown = user.learnDuration;
    addTearDown(() {
      player.dispose();
      user.dispose();
    });

    final bare = _song('bare');
    user.toggleLike(bare);
    await player.playQueue([bare], start: 0);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    engine.length(const Duration(minutes: 3, seconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(user.stored('bare')?.duration, const Duration(minutes: 3, seconds: 20));

    // A song that already has a length keeps it.
    final known = _song('known', duration: const Duration(minutes: 2));
    user.toggleLike(known);
    await player.playQueue([known], start: 0);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    engine.length(const Duration(minutes: 9));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(user.stored('known')?.duration, const Duration(minutes: 2));
  });
}
