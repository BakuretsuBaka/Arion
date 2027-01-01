import 'dart:io';

import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/jam_player.dart';
import 'package:arion/ui/jam_sheet.dart';
import 'package:arion/ui/lyrics_view.dart';
import 'package:arion/ui/widgets/jam_parts.dart';
import 'package:arion/ui/widgets/mini_player.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:arion/ui/widgets/track_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'jam_test.dart' show FakePlayer;

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
}

/// Has words for every song, and says which ones were asked for.
class _Words extends LyricsService {
  final asked = <String>{};
  @override
  Lyrics? cached(Track t) {
    asked.add(t.title);
    return Lyrics(synced: [for (var i = 0; i < 30; i++) LyricLine(Duration(seconds: i * 10), 'line $i')]);
  }

  @override
  bool knownMissing(Track t) => false;
  @override
  bool isLoading(Track t) => false;
}

/// A guest whose host lets them do everything.
class _Guest extends JamService {
  _Guest() : super(FakePlayer(), const []) {
    role = JamRole.guest;
    hostName = 'Kim';
    others = ['Sam', 'Robin'];
    nowPlaying = JamTrack(id: _song('one').id, title: 'Song one', artist: 'Band', durationMs: 200000, track: _song('one'));
    playing = true;
    upNext = [
      const JamTrack(id: 'a', title: 'Song a', artist: 'Band', addedBy: 'Robin'),
      const JamTrack(id: 'b', title: 'Song b', artist: 'Band'),
    ];
  }
  final log = <String>[];
  @override
  bool get canControl => role == JamRole.guest && hostAllowsControl;
  Duration at = const Duration(seconds: 50);
  @override
  Duration get position => at;
  @override
  void toggle() => log.add('toggle');
  @override
  void skip() => log.add('skip');
  @override
  void previous() => log.add('previous');
  @override
  void seek(Duration to) => log.add('seek ${to.inSeconds}');
  @override
  void playNow(JamTrack t) => log.add('play ${t.id}');
  @override
  void removeSong(JamTrack t) => log.add('remove ${t.id}');
  @override
  Future<void> stop() async {
    role = JamRole.off;
    notifyListeners();
  }
}

Track _song(String t) => Track(id: 'saavn:$t', title: 'Song $t', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/$t.mp3', duration: const Duration(minutes: 3));

void main() {
  late PlayerService player;
  late _Words words;
  setUp(() => words = _Words());

  Future<void> show(WidgetTester tester, JamService jam, {Size size = const Size(390, 844), Widget? body}) async {
    final dir = Directory.systemTemp.createTempSync('arion-jam-ui');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<JamService>.value(value: jam),
        ChangeNotifierProvider<LyricsService>.value(value: words),
        ChangeNotifierProvider.value(value: DownloadService(resolver)),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.red, brightness: Brightness.dark), visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
        home: Scaffold(body: body ?? const SizedBox(), bottomNavigationBar: const MiniPlayer()),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  }

  testWidgets('a guest’s small player has whose Jam it is on top, and the controls of the own one', (tester) async {
    final jam = _Guest();
    await show(tester, jam, body: Column(children: [TrackTile(track: _song('one'), onTap: () {}), TrackTile(track: _song('two'), onTap: () {})]));
    expect(find.text('Kim’s Jam'), findsOneWidget);
    expect(find.byType(JamAvatar), findsNWidgets(3));
    // The Jam's song is marked in lists.
    expect(find.descendant(of: find.byType(TrackTile).first, matching: find.byIcon(Icons.equalizer_rounded)), findsOneWidget);
    expect(find.byIcon(Icons.equalizer_rounded), findsOneWidget);
    expect(find.descendant(of: find.byType(MiniPlayer), matching: find.byType(LikeButton)), findsOneWidget);
    await tester.tap(find.byTooltip('Pause'));
    expect(jam.log, ['toggle']);
    expect(tester.takeException(), isNull);
    await end(tester);
  });

  testWidgets('the Jam’s sheet shows the queue and who added what, and goes when the Jam does', (tester) async {
    final jam = _Guest();
    await show(tester, jam);
    await tester.tap(find.text('Kim’s Jam'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(JamSheet), findsOneWidget);
    expect(find.byTooltip('Added by Robin'), findsOneWidget);
    await tester.tap(find.text('Song b'));
    await tester.tap(find.byTooltip('Remove from queue').first);
    expect(jam.log, ['play b', 'remove a']);
    await tester.tap(find.text('Leave'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(JamSheet), findsNothing);
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(tester.takeException(), isNull);
    await end(tester);
  });

  for (final size in [const Size(390, 844), const Size(360, 640), const Size(1300, 800)]) {
    testWidgets('a guest’s large player controls the Jam, at ${size.width.round()} wide', (tester) async {
      final jam = _Guest();
      await show(tester, jam, size: size);
      await tester.tap(find.descendant(of: find.byType(MiniPlayer), matching: find.text('Song one')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final page = find.byType(JamPlayerPage);
      expect(page, findsOneWidget);
      expect(find.text(formatDuration(const Duration(milliseconds: 200000))), findsOneWidget);
      for (final (tip, log) in [('Previous', 'previous'), ('Next', 'skip')]) {
        await tester.tap(find.descendant(of: page, matching: find.byTooltip(tip)));
        expect(jam.log.last, log);
      }
      await tester.tap(find.byType(Slider));
      expect(jam.log.last, 'seek 100');
      await tester.tap(find.descendant(of: page, matching: find.byTooltip('Queue')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(JamSheet), findsOneWidget);
      // The host ends it: both go.
      await jam.stop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(JamSheet), findsNothing);
      expect(page, findsNothing);
      expect(tester.takeException(), isNull);
      await end(tester);
    });
  }

  for (final size in [const Size(390, 844), const Size(1300, 800)]) {
    testWidgets('a guest sees the words of the Jam’s song without listening here, at ${size.width.round()} wide', (tester) async {
      final jam = _Guest();
      await show(tester, jam, size: size);
      await tester.tap(find.descendant(of: find.byType(MiniPlayer), matching: find.text('Song one')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final wide = size.width > 760;
      expect(find.byType(LyricsCard), wide ? findsOneWidget : findsNothing);
      await tester.tap(wide ? find.byType(LyricsCard) : find.byTooltip('Lyrics'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final page = find.byType(LyricsPage);
      expect(page, findsOneWidget);
      Color colour(String line) => tester.widget<AnimatedDefaultTextStyle>(find.ancestor(of: find.descendant(of: page, matching: find.text(line)), matching: find.byType(AnimatedDefaultTextStyle)).first).style.color!;
      final scheme = Theme.of(tester.element(page)).colorScheme;
      expect(colour('line 5'), lyricColor(scheme, 5, 5));
      jam.at = const Duration(seconds: 71);
      await tester.pump(const Duration(milliseconds: 300));
      // The view has come to rest at the new line.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(colour('line 7'), lyricColor(scheme, 7, 7));
      await tester.tap(find.descendant(of: page, matching: find.text('line 8')));
      expect(jam.log.last, 'seek 80');

      // A remix runs at its own speed and has its original's words.
      jam
        ..nowPlaying = JamTrack(id: 'remix:1', title: 'Song fast', artist: 'Band', durationMs: 100000, fx: const RemixFx(speed: 2).toJson(),
            original: const JamTrack(id: 'saavn:two', title: 'Song two', artist: 'Band'))
        ..at = const Duration(seconds: 30)
        ..notifyListeners();
      await tester.pump(const Duration(milliseconds: 300));
      // The view has come to rest at the new line.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(words.asked, {'Song one', 'Song two'});
      expect(colour('line 6'), lyricColor(scheme, 6, 6));
      await tester.tap(find.descendant(of: page, matching: find.text('line 8')));
      expect(jam.log.last, 'seek 40');

      // Without the host's leave the lines are only to read.
      final said = jam.log.length;
      jam
        ..hostAllowsControl = false
        ..notifyListeners();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.descendant(of: page, matching: find.text('line 7')), warnIfMissed: false);
      expect(jam.log, hasLength(said));
      expect(find.descendant(of: page, matching: find.byTooltip('Pause')), findsNothing);
      expect(tester.takeException(), isNull);
      await end(tester);
    });
  }

  testWidgets('a guest sees the song a station has on', (tester) async {
    final jam = _Guest()
      ..nowPlaying = const JamTrack(id: 'radio:1', title: 'Waves FM', artist: 'Norway', kind: 'radio')
      ..onAir = 'Band - Tide';
    await show(tester, jam);
    expect(find.text('Band - Tide'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(MiniPlayer), matching: find.text('Waves FM')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.descendant(of: find.byType(JamPlayerPage), matching: find.text('Band - Tide')), findsOneWidget);
    expect(find.byTooltip('Lyrics'), findsNothing);
    expect(tester.takeException(), isNull);
    await end(tester);
  });

  test('a station has no words, a host’s file is looked up by name', () {
    expect(jamSongOfLyrics(const JamTrack(id: 'r', title: 'Waves FM', artist: '', kind: 'radio')), isNull);
    final file = jamSongOfLyrics(const JamTrack(id: 'file:1a', title: 'Mine', artist: 'Band', file: true, durationMs: 1000))!;
    expect([file.title, file.artist, file.duration, file.path], ['Mine', 'Band', const Duration(seconds: 1), null]);
  });

  testWidgets('the host’s small player has the Jam on top, a device button, and stays low', (tester) async {
    final jam = JamService(FakePlayer(), const [])..role = JamRole.host;
    await show(tester, jam);
    // Nothing plays yet: the Jam is there all the same.
    expect(find.text('Your Jam'), findsOneWidget);
    await tester.runAsync(() => player.playQueue([_song('one'), _song('two')]));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Your Jam'), findsOneWidget);
    expect(find.byTooltip('Devices'), findsOneWidget);
    await tester.tap(find.text('Your Jam'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.descendant(of: find.byType(JamSheet), matching: find.text('Song two')), findsOneWidget);
    await tester.tap(find.byTooltip('Remove from queue'));
    await tester.pump();
    expect(player.upNext, isEmpty);
    Navigator.of(tester.element(find.byType(JamSheet))).pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    jam
      ..role = JamRole.off
      ..notifyListeners();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(JamStrip), findsNothing);
    // The card and the 4 above and below it.
    expect(tester.getSize(find.byType(MiniPlayer)).height, 60 + 8);
    await end(tester);
  });
}
