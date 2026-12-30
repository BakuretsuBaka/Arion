import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/audio_output.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/widgets/mini_player.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
  @override
  Future<void> seek(Duration duration) async {}
  @override
  Future<void> playOrPause({bool notify = true}) async {
    state = state.copyWith(playing: !state.playing);
    playingController.add(state.playing);
  }
}

void main() {
  for (final size in [const Size(390, 800), const Size(1300, 800)]) {
    testWidgets('right-clicking the player bar offers the playback speed, at ${size.width.round()} wide', (tester) async {
      final dir = Directory.systemTemp.createTempSync('arion-player-menu');
      addTearDown(() => dir.deleteSync(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService(await SharedPreferences.getInstance());
      final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
      final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'My own song', artist: 'Me', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider(create: (_) => LibraryService(user)),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider(create: (_) => DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
        ],
        child: const MaterialApp(home: Scaffold(bottomNavigationBar: MiniPlayer())),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('My own song'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.textContaining('Playback speed'), findsOneWidget);
    });
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.windows]) {
    testWidgets('a wide window has the buttons that work there, on ${platform.name}', (tester) async {
      final tablet = platform == TargetPlatform.iOS;
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const output = MethodChannel('arion/output');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(output, (_) async => {'kind': 'bluetooth', 'name': 'Kitchen speaker'});
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(output, null));
      final dir = Directory.systemTemp.createTempSync('arion-tablet-bar');
      addTearDown(() => dir.deleteSync(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService(await SharedPreferences.getInstance());
      final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
      final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1180, 820);
      addTearDown(tester.view.reset);
      await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'My own song', artist: 'Me', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider(create: (_) => LibraryService(user)),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider(create: (_) => DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
        ],
        child: MaterialApp(theme: ThemeData(visualDensity: VisualDensity.compact), home: const Scaffold(bottomNavigationBar: MiniPlayer())),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      // One for the whole app, made in an earlier test.
      await AudioOutput.instance.refresh();
      await tester.pump();
      expect(find.byIcon(Icons.bluetooth_audio_rounded), tablet ? findsOneWidget : findsNothing);
      expect(find.byTooltip('Mini player'), tablet ? findsNothing : findsOneWidget);
      expect(find.byTooltip('Mute'), findsOneWidget);
      for (final width in [1024.0, 840.0]) {
        tester.view.physicalSize = Size(width, 820);
        await tester.pump();
        expect(tester.getRect(find.byTooltip('Now playing view')).right, lessThanOrEqualTo(width));
      }
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('swiping the phone player skips on and back, also slowly and from blank space', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-player-swipe');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    Track song(String id) => Track(id: 'saavn:$id', title: 'Song $id', artist: 'Me', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$id.mp3');
    await tester.runAsync(() => player.playQueue([song('a'), song('b')]));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider(create: (_) => LibraryService(user)),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider(create: (_) => DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))),
      ],
      child: const MaterialApp(home: Scaffold(bottomNavigationBar: MiniPlayer())),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    // Between the title and the buttons, where nothing is drawn.
    await tester.timedDragFrom(Offset(230, tester.getCenter(find.text('Song a')).dy), const Offset(-180, 0), const Duration(seconds: 1));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(player.current?.title, 'Song b');

    // And back: a short, quick flick to the right.
    await tester.fling(find.text('Song b'), const Offset(80, 0), 1000);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(player.current?.title, 'Song a');
  });
}
