import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/lyrics_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
  @override
  Future<void> play() async => playingController.add(true);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> playOrPause() async {
    _paused = !_paused;
    playingController.add(!_paused);
  }

  bool _paused = false;
}


void main() {
  testWidgets('the full lyrics page shows whether the song is paused', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('arion_lyrics_button')))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final settings = SettingsService(await SharedPreferences.getInstance())..lyricsEnabled = false;
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final song = Track(id: 'link:a', title: 'A', artist: 'B', album: 'C', origin: TrackOrigin.link, uri: 'https://audio.example.invalid/a.mp3');
    await tester.runAsync(() => player.playQueue([song]));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: player),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider(create: (_) => LyricsService(dir: () async => dir)),
      ],
      child: const MaterialApp(home: LyricsPage()),
    ));
    await tester.pump();
    expect(find.byTooltip('Pause'), findsOneWidget);
    await tester.runAsync(() => player.toggle());
    await tester.pump(const Duration(seconds: 1));
    expect(player.playing, isFalse);
    expect(find.byTooltip('Play'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
