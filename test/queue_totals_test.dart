import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/equalizer_page.dart';
import 'package:arion/ui/queue_page.dart';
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
  Future<void> setRate(double rate) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('totals in the queue are on until turned off', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect(settings.queueTotals, isTrue);
    settings.queueTotals = false;
    expect(settings.queueTotals, isFalse);
  });

  Future<(SettingsService, PlayerService, UserLibrary)> setUpApp(WidgetTester tester) async {
    late SettingsService settings;
    late UserLibrary user;
    late PlayerService player;
    late Directory dir;
    // Real files and timers: outside the test's fake clock.
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      settings = SettingsService(await SharedPreferences.getInstance());
      dir = await Directory.systemTemp.createTemp('arion_totals');
      user = await UserLibrary.load(directory: dir);
      player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    });
    addTearDown(() async {
      player.dispose();
      user.dispose();
      // A save may still be writing into it.
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // The system clears its temporary files anyway.
      }
    });
    return (settings, player, user);
  }

  final downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()));
  Widget app(SettingsService settings, PlayerService player, UserLibrary user, Widget page) => MultiProvider(
    providers: [
      ChangeNotifierProvider<SettingsService>.value(value: settings),
      ChangeNotifierProvider<PlayerService>.value(value: player),
      ChangeNotifierProvider<UserLibrary>.value(value: user),
      ChangeNotifierProvider<DownloadService>.value(value: downloads),
    ],
    child: MaterialApp(home: Scaffold(body: page)),
  );

  testWidgets('the queue shows counts and times only when the setting is on', (tester) async {
    final (settings, player, user) = await setUpApp(tester);
    Track song(String n) => Track(id: 'saavn:$n', title: n, artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$n', duration: const Duration(minutes: 3, seconds: 30));
    await tester.runAsync(() => player.playQueue([song('a'), song('b'), song('c')]));
    settings.queueTotals = false;
    await tester.pumpWidget(app(settings, player, user, const QueuePage()));
    expect(find.textContaining('7:00'), findsNothing);
    settings.queueTotals = true;
    await tester.pump();
    expect(find.textContaining('7:00'), findsOneWidget);
    settings.queueTotals = false;
    await tester.pump();
    expect(find.textContaining('7:00'), findsNothing);
  });

  testWidgets('on repeat, only what was added to the queue has a time', (tester) async {
    final (settings, player, user) = await setUpApp(tester);
    Track song(String n) => Track(id: 'saavn:$n', title: n, artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$n', duration: const Duration(minutes: 3, seconds: 30));
    await tester.runAsync(() async {
      await player.playQueue([song('a'), song('b'), song('c')]);
      player.addAllToQueue([song('d')]);
      player.cycleRepeat();
    });
    await tester.pumpWidget(app(settings, player, user, const QueuePage()));
    expect(find.textContaining('1 song'), findsOneWidget);
    expect(find.textContaining('1 song · 03:30'), findsOneWidget);
    expect(find.textContaining('2 songs'), findsOneWidget);
    // One sign, on the list that repeats; none without the times.
    expect(find.byIcon(Icons.all_inclusive_rounded), findsOneWidget);
    settings.queueTotals = false;
    await tester.pump();
    expect(find.byIcon(Icons.all_inclusive_rounded), findsNothing);
    settings.queueTotals = true;
    await tester.pump();
    // The current song has play or pause where other rows have their heart.
    expect(find.byIcon(Icons.favorite_border_rounded), findsNothing);
    expect(find.byIcon(Icons.pause_rounded).evaluate().length + find.byIcon(Icons.play_arrow_rounded).evaluate().length, greaterThan(0));
  });

  testWidgets('the song playing counts down beside “Now playing”', (tester) async {
    final (settings, player, user) = await setUpApp(tester);
    final song = Track(id: 'saavn:a', title: 'a', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a', duration: const Duration(minutes: 3, seconds: 30));
    await tester.runAsync(() => player.playQueue([song]));
    await tester.pumpWidget(app(settings, player, user, const QueuePage()));
    expect(find.text('03:30'), findsOneWidget);
    player.position = const Duration(seconds: 61);
    await tester.pump();
    expect(find.text('02:29'), findsOneWidget);
    // At double speed there is half as long to go.
    await tester.runAsync(() => player.setSpeed(2));
    await tester.pump();
    expect(find.text('01:14'), findsOneWidget);
    settings.queueTotals = false;
    await tester.pump();
    expect(find.text('01:14'), findsNothing);
  });

  testWidgets('Remove EQ boosts can be undone', (tester) async {
    final (settings, player, user) = await setUpApp(tester);
    settings.eqGains = [4, 2, -2, 2, 4];
    await tester.pumpWidget(app(settings, player, user, const EqualizerPage()));
    await tester.tap(find.text('Remove EQ boosts'));
    await tester.pump();
    expect(settings.eqGains, [0, -2, -6, -2, 0]);
    expect(find.text('EQ boosts removed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1)); // the message finishes sliding in
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(settings.eqGains, [4, 2, -2, 2, 4]);
  });
}
