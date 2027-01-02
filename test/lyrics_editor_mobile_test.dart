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
import 'package:arion/ui/lyrics_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
}

class _RecordingPlayer extends PlayerService {
  _RecordingPlayer(super.user, super.resolver, this.song)
      : super(player: Player(platformPlayer: _Quiet())) {
    duration = song.duration!;
  }

  final Track song;

  @override
  Track? get current => song;

  @override
  Future<void> seek(Duration d) async {
    position = d;
    notifyListeners();
  }

  double? practising;

  @override
  Future<void> practiseAt(double? rate) async => practising = rate;

  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }
}

class _TestLyrics extends LyricsService {
  @override
  Future<({Lyrics? lyrics, String? words})> forEditing(Track track) async => (
    lyrics: Lyrics(synced: Lyrics.parseLrc('[00:00.050]First sample line\n[00:09.950]Second sample line')),
    words: null,
  );
}

void main() {
  testWidgets('phone sync has legible selection and direct precision controls; desktop keeps manual line editing', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('arion-mobile-lyrics');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs)..lyricsEnabled = true..lyricsEditor = true;
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final song = Track(id: 'test:timed', title: 'Test recording', artist: 'Test artist',
      origin: TrackOrigin.link, duration: const Duration(seconds: 10));
    final player = _RecordingPlayer(user, resolver, song);
    final lyrics = _TestLyrics()..offline = true;
    final scheme = ColorScheme.fromSeed(seedColor: Colors.red, brightness: Brightness.dark)
      .copyWith(primary: Colors.red, primaryContainer: Colors.red, onPrimaryContainer: Colors.red);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: lyrics),
      ],
      child: MaterialApp(theme: ThemeData(colorScheme: scheme), home: LyricsEditorPage(track: song)),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sync'));
    await tester.pumpAndSettle();

    // The chosen line uses surface foreground colours, even with a red accent.
    final selected = tester.widget<Text>(find.text('First sample line'));
    expect(selected.style?.color, scheme.onSurface);
    expect(find.text('00:00.050'), findsNWidgets(2)); // Row + thumb-reachable control.
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('Line timestamp'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('−100 ms'));
    await tester.pumpAndSettle();
    expect(find.text('00:00.000'), findsNWidgets(2));
    await tester.tap(find.text('+100 ms'));
    await tester.pumpAndSettle();
    expect(find.text('00:00.100'), findsNWidgets(2));
    expect(find.byType(TextField), findsNothing);

    // The line being heard is marked.
    player.position = const Duration(seconds: 5);
    player.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget);
    player.position = Duration.zero;

    // Keep the existing capture workflow, with the next line selected.
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    expect(player.playing, isTrue);
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    player.position = const Duration(seconds: 2);
    await tester.pump();
    await tester.tap(find.text('Set timestamp & next'));
    await tester.pumpAndSettle();
    expect(find.text('00:02.000'), findsOneWidget);
    expect(find.text('00:09.950'), findsNWidgets(2));

    // A mistimed tap is taken back, and the line chosen again.
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('00:02.000'), findsNothing);
    player.position = const Duration(seconds: 2);
    await tester.pump();
    await tester.tap(find.text('Set timestamp & next'));
    await tester.pumpAndSettle();
    expect(find.text('00:02.000'), findsOneWidget);

    await tester.tap(find.text('1×'));
    await tester.pumpAndSettle();
    expect(player.practising, 0.75);

    // Nudge only the selected source timestamp and clamp to the recording.
    await tester.tap(find.text('+100 ms'));
    await tester.pumpAndSettle();
    expect(find.text('00:10.000'), findsNWidgets(2));
    expect(find.text('00:02.000'), findsOneWidget);
    expect(player.position, const Duration(seconds: 2));

    // Precise entry is still available, using a decimal keyboard instead of QWERTY.
    await tester.tap(find.byTooltip('Line timestamp'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).keyboardType,
      const TextInputType.numberWithOptions(decimal: true));
    await tester.enterText(find.byType(TextField), '9,875');
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '9,875');
    // Deliberately save before pumping the next frame: the live input must win.
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Save')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('00:09.875'), findsNWidgets(2));

    await tester.tap(find.byTooltip('Line timestamp'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, '−100 ms')).onPressed, isNull);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, '+100 ms')).onPressed, isNull);
    player.position = const Duration(seconds: 3);
    await tester.pump();
    await tester.tap(find.text('Set timestamp & next'));
    await tester.pumpAndSettle();
    expect(find.text('00:03.000'), findsOneWidget);
    expect(find.text('2 of 2 lines synchronized'), findsOneWidget);

    // A wide window still has the per-line pencil and keyboard editing.
    tester.view.physicalSize = const Size(1000, 760);
    await tester.pumpAndSettle();
    expect(find.text('−100 ms'), findsNothing);
    expect(find.byTooltip('Line timestamp'), findsNWidgets(2));
    await tester.tap(find.text('First sample line'));
    await tester.pumpAndSettle();
    final tile = tester.widget<ListTile>(find.ancestor(of: find.text('First sample line'), matching: find.byType(ListTile)));
    expect(tile.selected, isTrue);
    expect(tile.selectedColor, scheme.onSurface);
    expect(tile.selectedTileColor, scheme.surfaceContainerHigh);
    await tester.tap(find.byTooltip('Line timestamp').first);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).keyboardType, TextInputType.text);
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '00:02.000');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // The preview follows the song, and leads back to a line that is off.
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(find.text('Set timestamp & next'), findsNothing);
    player.position = const Duration(milliseconds: 2500);
    player.notifyListeners();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text('First sample line')).style?.color, scheme.primary);
    await tester.tap(find.text('Second sample line'));
    await tester.pumpAndSettle();
    expect(player.position, const Duration(seconds: 3));
    expect(tester.widget<Text>(find.text('Second sample line')).style?.color, scheme.primary);
    await tester.tap(find.text('Fix this line'));
    await tester.pumpAndSettle();
    expect(find.text('Set timestamp & next'), findsOneWidget);
    expect(player.position, const Duration(seconds: 1));
    expect(tester.takeException(), isNull);

    // A line is played from a little before it.
    await tester.tap(find.text('Second sample line'));
    await tester.pumpAndSettle();
    expect(player.position, const Duration(seconds: 1));

    // Leaving keeps the edit, and it is there the next time.
    expect(settings.lyricsDraft(song.id), isNotNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    expect(player.practising, isNull);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: lyrics),
      ],
      child: MaterialApp(home: LyricsEditorPage(track: song)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Your unfinished edit is back.'), findsOneWidget);
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(settings.lyricsDraft(song.id), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    player.dispose();
    lyrics.dispose();
    settings.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
