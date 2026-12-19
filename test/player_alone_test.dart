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

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Track song(String name) => Track(id: 'saavn:$name', title: name, artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$name');

  test('a song played alone leaves out what was queued before, a normal one keeps it', () async {
    final dir = await Directory.systemTemp.createTemp('arion_alone');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    addTearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    await player.playQueue([song('a'), song('b')]);
    player.addToQueue(song('mine'));
    await player.playQueue([song('c')]);
    expect(player.upNext.map((t) => t.title), ['mine'], reason: 'queued songs stay, like Spotify');
    await player.playQueue([song('d')], alone: true);
    expect(player.upNext, isEmpty);
  });
}
