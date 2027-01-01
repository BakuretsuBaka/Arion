import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/widgets/mini_player.dart';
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
  Future<void> open(Playable playable, {bool play = true}) async {}
  @override
  Future<void> seek(Duration duration) async {}
  @override
  Future<void> playOrPause({bool notify = true}) async {
    state = state.copyWith(playing: !state.playing);
    playingController.add(state.playing);
  }
}

class _Nobody extends ChangeNotifier implements JamPlayer {
  @override
  String? liveTitle;
  @override
  dynamic noSuchMethod(Invocation invocation) => switch (invocation.memberName) {
        #current => null,
        #playing => false,
        #index => -1,
        #queueLength => 0,
        #queue || #upNext => const <Track>[],
        _ => super.noSuchMethod(invocation),
      };
}

void main() {
  for (final size in [const Size(390, 800), const Size(1300, 800)]) {
    testWidgets('a guest’s player bar shows the Jam, at ${size.width.round()} wide', (tester) async {
      final dir = Directory.systemTemp.createTempSync('arion-jam-bar');
      addTearDown(() => dir.deleteSync(recursive: true));
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService(await SharedPreferences.getInstance());
      final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
      final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
      final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
      final jam = JamService(_Nobody(), const []);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'My own song', artist: 'Me', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));

      Future<void> show() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: user),
            ChangeNotifierProvider<PlayerService>.value(value: player),
            ChangeNotifierProvider<JamService>.value(value: jam),
          ],
          child: const MaterialApp(home: Scaffold(bottomNavigationBar: MiniPlayer())),
        ));
        await tester.pump(const Duration(milliseconds: 300));
      }

      await show();
      expect(find.text('My own song'), findsOneWidget);
      expect(find.text('Jam'), findsNothing);

      jam.role = JamRole.guest;
      jam.nowPlaying = const JamTrack(id: 'x', title: 'Shared song', artist: 'Host fave');
      jam.playing = true;
      jam.notifyListeners();
      await show();
      expect(find.text('Shared song'), findsOneWidget);
      expect(find.text('My own song'), findsNothing);
      expect(find.byTooltip('Next'), findsOneWidget);
      expect(tester.takeException(), isNull);

      jam.hostAllowsControl = false;
      jam.notifyListeners();
      await tester.pump();
      expect(find.byTooltip('Next'), findsNothing);

      // Playing something of your own brings your own bar back.
      await tester.runAsync(player.play);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('My own song'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      player.dispose();
    });
  }

  testWidgets('while in a Jam, adding to the queue goes to the Jam and the own queue stays', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-jam-takeover');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    Track song(String t) => Track(id: 'saavn:$t', title: t, artist: 'A', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$t.mp3');
    await tester.runAsync(() => player.playQueue([song('one')]));

    final taken = <String>[];
    var inJam = true;
    player.jamTakeover = (tracks, {bool next = false}) {
      if (!inJam) return false;
      taken.add('${[for (final t in tracks) t.title].join('+')}${next ? ' (next)' : ''}');
      return true;
    };
    player.addToQueue(song('two'));
    player.addToQueue(song('three'), next: true);
    player.addAllToQueue([song('four'), song('five')]);
    expect(taken, ['two', 'three (next)', 'four+five']);
    expect(player.queue.map((t) => t.title), ['one']);

    // Playing a song in a Jam puts that one song into the Jam.
    final played = <String>[];
    player.jamPlay = (t) {
      if (!inJam) return false;
      played.add(t.title);
      return true;
    };
    await tester.runAsync(() => player.playQueue([song('x'), song('y'), song('z')], start: 1));
    await tester.runAsync(() => player.playQueue([song('solo')]));
    expect(played, ['y', 'solo']);
    expect(player.current?.title, 'one');

    inJam = false;
    player.addToQueue(song('six'));
    expect(player.queue.map((t) => t.title), ['one', 'six']);
    await tester.runAsync(() => player.playQueue([song('mine')]));
    expect(player.current?.title, 'mine');
    player.dispose();
  });
}
