import 'dart:convert';
import 'dart:io';

import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/l10n/tr.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/ui/lyrics_search.dart';
import 'package:arion/ui/widgets/load_failed.dart';
import 'package:arion/ui/widgets/sleep_timer.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

final _song = Track(id: 'a', title: 'Green', artist: 'Ann', origin: TrackOrigin.saavn, uri: 'https://example.invalid/a.mp3', duration: const Duration(seconds: 200));

class _Player extends ChangeNotifier implements PlayerService {
  bool on = true;
  var toggles = 0;
  Duration? timer;
  @override
  bool isOn(PlayContext? context) => on && context != null;
  @override
  bool playingOrStarting = true;
  @override
  bool shuffleSetting = false;
  @override
  Track? get current => _song;
  @override
  DateTime? sleepAt;
  @override
  bool sleepAfterSong = false;
  @override
  bool get sleepActive => sleepAt != null;
  @override
  void setSleepTimer(Duration? after, {bool endOfSong = false}) => timer = after;
  @override
  Future<void> toggle() async {
    toggles++;
    playingOrStarting = !playingOrStarting;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Widget app(List<dynamic> providers, Widget home, {double scale = 1}) => MultiProvider(
        providers: [...providers.cast()],
        child: MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
          home: home,
        ),
      );

  testWidgets('a list’s play button pauses it and goes on, and starts only another', (tester) async {
    final player = _Player();
    var started = 0;
    await tester.pumpWidget(app([ChangeNotifierProvider<PlayerService>.value(value: player)],
        Scaffold(body: PlayRow(playing: PlayContext.liked, onPlay: () => started++))));
    await tester.tap(find.byTooltip('Pause'));
    await tester.pump();
    await tester.tap(find.byTooltip('Play'));
    await tester.pump();
    expect((player.toggles, started), (2, 0));
    player
      ..on = false
      ..toggle();
    await tester.pump();
    await tester.tap(find.byTooltip('Play'));
    expect(started, 1);
  });

  test('the time left of the sleep timer', () {
    final player = _Player(), now = DateTime(2027);
    expect(sleepTimeLeft(player, now), isNull);
    player.sleepAt = now.add(const Duration(minutes: 5, seconds: 7));
    expect(sleepTimeLeft(player, now), '5:07 left');
    player.sleepAt = now.add(const Duration(hours: 1, minutes: 2));
    expect(sleepTimeLeft(player, now), '1:02:00 left');
    expect(sleepTimeLeft(player, now.add(const Duration(hours: 3))), '0:00 left');
  });

  testWidgets('a sleep timer of any length', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final player = _Player();
    await tester.pumpWidget(app([ChangeNotifierProvider<PlayerService>.value(value: player)],
        Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => showSleepTimer(context), child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Other time…'));
    await tester.tap(find.text('Other time…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '20');
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(player.timer, const Duration(minutes: 20));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('lyrics are chosen and timed on a small phone with large German text', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('arion_choose');
    addTearDown(() => dir.deleteSync(recursive: true));
    Lang.set('de', 'de');
    addTearDown(() => Lang.set('en', 'en'));
    final lyrics = LyricsService(
      dir: () async => dir,
      client: MockClient((_) async => http.Response(jsonEncode([
            {'trackName': 'Green with a rather long name', 'artistName': 'Ann', 'duration': 200, 'syncedLyrics': '[00:10.00]first words\n[00:12.00]second'},
          ]), 200)),
    );
    addTearDown(lyrics.dispose);
    await tester.pumpWidget(app([ChangeNotifierProvider.value(value: lyrics)], LyricsSearchPage(track: _song), scale: 1.3));
    await tester.pumpAndSettle();
    expect(find.textContaining('first words'), findsOneWidget);
    await tester.pumpWidget(app([ChangeNotifierProvider.value(value: lyrics)], Scaffold(body: LyricsTiming(track: _song)), scale: 1.3));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text('+0.5'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(lyrics.shiftOf(_song), const Duration(milliseconds: 500));
    expect(find.text('0.5 s später'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('what could not be loaded can be tried again', (tester) async {
    var again = 0;
    await tester.pumpWidget(MaterialApp(home: LoadFailed.of(const SocketException('x'), onRetry: () => again++)));
    await tester.tap(find.text('Try again'));
    expect(again, 1);
  });
}
