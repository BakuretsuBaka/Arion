import 'dart:io';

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
  final calls = <String>[];
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> pause() async {}
  @override
  // ignore: must_call_super
  Future<void> dispose({int code = 0}) async => calls.add('dispose');
}

void main() {
  test('quitting closes the audio engine once, before the app ends', () async {
    final dir = await Directory.systemTemp.createTemp('arion_shutdown');
    addTearDown(() => dir.delete(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));

    await player.shutdown();
    await player.shutdown();
    expect(engine.calls, ['stop', 'dispose']);

    // Closing the window afterwards does not close it a second time.
    player.dispose();
    user.dispose();
    expect(engine.calls, ['stop', 'dispose']);
  });
}
