import 'dart:async';
import 'package:arion/services/waveform.dart';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/year_recap.dart';
import 'package:arion/services/recap_season.dart';
import 'package:arion/ui/recap_art.dart';
import 'package:arion/services/recap_playlist.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/recap_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
  @override
  Future<void> seek(Duration duration) async {}
}

Track song(int n, {String artist = 'Band', String album = 'Record'}) => Track(
  id: 'saavn:$n', title: 'Song $n', artist: artist, album: album, origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n', duration: const Duration(minutes: 3),
);

Future<(UserLibrary, ListeningHistory, Directory)> open() async {
  final dir = Directory.systemTemp.createTempSync('arion_recap');
  final user = await UserLibrary.load(directory: dir);
  final history = await ListeningHistory.load(File(p.join(dir.path, 'history.json')));
  return (user, history, dir);
}

void main() {
  test('a year is counted from its plays', () async {
    final (_, history, _) = await open();
    // Song 1: 3 plays, song 2: 2 plays (later), song 3: 2 plays (earlier), 12 more once.
    for (final (n, day) in [(1, 1), (1, 2), (1, 3), (3, 5), (3, 6), (2, 10), (2, 11)]) {
      history.record(song(n), DateTime(2026, 3, day, 12));
    }
    for (var n = 10; n < 22; n++) {
      history.record(song(n, artist: 'Other'), DateTime(2026, 7, 1, 8));
    }
    history.record(song(99), DateTime(2025, 5, 5));
    final recap = history.recap(2026)!;
    expect(recap.plays, 19);
    expect(recap.songs, 15);
    expect([for (final s in recap.topSongs.take(3)) s.track.id], ['saavn:1', 'saavn:2', 'saavn:3']);
    // The twelve songs by one artist outweigh the seven by another.
    expect([for (final a in recap.topArtists) (a.name, a.plays)], [('Other', 12), ('Band', 7)]);
    expect(recap.listened, const Duration(minutes: 57));
    expect(recap.days, 8);
    expect(recap.longestStreak, 3);
    expect(recap.busiestDay, DateTime(2026, 7, 1));
    expect(recap.busiestMonth, 7);
    expect(history.years, [2026, 2025]);
    expect(history.recap(2024), isNull);
  });

  test('the Top Songs playlist is made once, in the recap’s season', () async {
    final (user, history, _) = await open();
    for (var n = 0; n < 12; n++) {
      for (var k = 0; k <= n; k++) {
        history.record(song(n), DateTime(2026, 4, 1 + k));
      }
    }
    RecapPlaylist.makeDue(user, history, now: DateTime(2026, 12, 14));
    expect(user.playlists, isEmpty);
    RecapPlaylist.makeDue(user, history, now: DateTime(2026, 12, 15));
    final list = user.playlists.single;
    expect(list.name, 'Your Top Songs 2026');
    expect(list.trackIds.first, 'saavn:11');
    expect(list.trackIds, hasLength(12));
    // Needs listening history and smart playlists, in the season.
    expect(RecapPlaylist.isSeason(DateTime(2026, 12, 20), history: false), isFalse);
    expect(RecapPlaylist.isSeason(DateTime(2026, 12, 20), smart: false), isFalse);
    expect(
      [for (final day in [DateTime(2026, 12, 14, 23), DateTime(2026, 12, 15), DateTime(2026, 12, 31), DateTime(2027, 1, 1), DateTime(2027, 1, 15, 23), DateTime(2027, 1, 16)]) RecapPlaylist.seasonYear(day)],
      [null, 2026, 2026, 2026, 2026, null],
    );
    // Once a year: starting again in December adds no second one.
    RecapPlaylist.makeDue(user, history, now: DateTime(2026, 12, 20));
    expect(user.playlists, hasLength(1));
    // Deleted on purpose: it stays gone, then and in January.
    user.deletePlaylist(list);
    RecapPlaylist.makeDue(user, history, now: DateTime(2026, 12, 21));
    RecapPlaylist.makeDue(user, history, now: DateTime(2027, 1, 5));
    expect(user.playlists, isEmpty);
    await history.flush();
    await user.flush();
  });

  test('a playlist of yours with the same name is not taken for the generated one', () async {
    final (user, history, _) = await open();
    for (var n = 0; n < 12; n++) {
      history.record(song(n), DateTime(2026, 4, 1 + n));
    }
    final mine = user.createPlaylist('Your Top Songs 2026', tracks: [song(1)]);
    final made = RecapPlaylist.makeDue(user, history, now: DateTime(2026, 12, 16))!;
    expect(made.id, isNot(mine.id));
    expect(user.playlists, hasLength(2));
    expect(mine.trackIds, ['saavn:1']);
    // Another device made it: same id, so it is not made twice.
    final other = (await open());
    other.$1.createPlaylist('Dein Top-Songs 2026', id: made.id);
    for (var n = 0; n < 12; n++) {
      other.$2.record(song(n), DateTime(2026, 4, 1 + n));
    }
    expect(RecapPlaylist.makeDue(other.$1, other.$2, now: DateTime(2027, 1, 2))!.id, made.id);
    expect(other.$1.playlists, hasLength(1));
  });

  test('listening time is what was heard, older plays count the whole song', () async {
    final (user, history, dir) = await open();
    final at = DateTime(2026, 5, 1, 12);
    // Skipped after 30 s: half a minute, not the whole three.
    final skipped = history.record(song(1), at);
    history.heard(song(1).id, skipped, const Duration(seconds: 30));
    // Listened to the end.
    final whole = history.record(song(2), at.add(const Duration(hours: 1)));
    history.heard(song(2).id, whole, const Duration(minutes: 3));
    // From before time was measured.
    history.record(song(3), at.add(const Duration(hours: 2)));
    final recap = history.recap(2026)!;
    expect(recap.listened, const Duration(seconds: 30 + 180 + 180));
    expect(recap.estimated, isTrue);
    // And it survives a restart and a backup.
    await history.flush();
    final again = await ListeningHistory.load(File(p.join(dir.path, 'history.json')));
    expect(again.recap(2026)!.listened, recap.listened);
    // The same row twice in one import counts once.
    again.merge({'tracks': {song(9).id: song(9).toJson()}, 'plays': [[song(9).id, at.millisecondsSinceEpoch], [song(9).id, at.millisecondsSinceEpoch]]});
    expect(again.recap(2026)!.plays, 4);
    await user.flush();
  });

  test('last year’s plays are kept into the next one', () async {
    final (_, history, _) = await open();
    final now = DateTime(2027, 3, 1);
    history.record(song(2), DateTime(now.year - 2, 12, 30));
    history.record(song(1), DateTime(now.year - 1, 1, 2));
    history.record(song(3), now);
    expect(history.length, 2);
  });

  test('in January the year that ended is still recapped, beside the one before it', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final (user, history, _) = await open();
    for (final year in [2025, 2026]) {
      for (var n = 0; n < 12; n++) {
        history.record(song(n), DateTime(year, 3, 1 + n));
      }
    }
    history.record(song(1), DateTime(2027, 1, 2));
    expect(history.recap(2026)!.before, isNotNull);
    var now = DateTime(2027, 1, 15, 22);
    final season = RecapSeason(prefs, user, history, settings, now: () => now)..refresh();
    expect(season.year, 2026);
    expect(season.topSongs?.name, 'Your Top Songs 2026');
    now = DateTime(2027, 1, 16);
    season.refresh();
    expect(season.year, isNull);
    // The season over, only last year is kept again.
    history.record(song(2), now);
    expect(history.years, [2027, 2026]);
    await history.flush();
    await user.flush();
  });

  test('the season’s recap is told once, and done when you reach its end', () async {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.ensureInitialized();
    final support = Directory.systemTemp.createTempSync('arion_recap_cover');
    addTearDown(() => support.deleteSync(recursive: true));
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => support.path);
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, null));
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final (user, history, _) = await open();
    var now = DateTime(2026, 12, 16);
    var drawn = 0;
    RecapSeason make() => RecapSeason(prefs, user, history, settings, now: () => now, drawCover: (year, plays) async {
      drawn++;
      return Uint8List.fromList([1, 2, 3]);
    });
    final season = make()..refresh();
    // Nothing to tell of yet.
    expect(season.year, isNull);
    expect(season.toAnnounce, isFalse);
    for (var n = 0; n < 12; n++) {
      history.record(song(n), DateTime(2026, 4, 1 + n));
    }
    season.refresh();
    expect(season.year, 2026);
    expect(season.toAnnounce, isTrue);
    expect(season.topSongs?.name, 'Your Top Songs 2026');
    for (var i = 0; i < 100 && season.topSongs!.cover == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(season.topSongs!.cover, endsWith('.png'));
    season.announced();
    expect(season.toAnnounce, isFalse);
    expect(make()..refresh(), isA<RecapSeason>().having((s) => s.toAnnounce, 'told again', false));
    expect(season.done, isFalse);
    // Another year's last page is not this one's.
    season.finish(2025);
    expect(season.done, isFalse);
    season.finish(2026);
    expect(season.done, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(drawn, 1);
    var changes = 0;
    season.addListener(() => changes++);
    settings.smartPlaylists = false;
    season.refresh();
    expect(season.year, isNull);
    expect(changes, 1);
    settings.smartPlaylists = true;
    season.refresh();
    expect(season.year, 2026);
    // Cleared: there is nothing to look back on, but the playlist stays.
    history.clear();
    season.refresh();
    expect([season.year, season.toAnnounce], [null, false]);
    expect(user.playlists.where((p) => p.name == 'Your Top Songs 2026'), hasLength(1));
    now = DateTime(2027, 1, 1);
    season.refresh();
    expect(season.year, isNull);
    expect(season.topSongs, isNull);
    // The playlist itself stays.
    expect(user.playlists.where((p) => p.name == 'Your Top Songs 2026'), hasLength(1));
  });

  testWidgets('the recap’s popup offers to show it or not', (tester) async {
    bool? answer;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => TextButton(onPressed: () async => answer = await showRecapReady(context, 2026), child: const Text('go'))),
    ));
    for (final (button, expected) in [('See my recap', true), ('Not now', false)]) {
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('Your 2026 recap is ready'), findsOneWidget);
      await tester.ensureVisible(find.text(button));
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(answer, expected);
    }
  });

  testWidgets('the recap page shows your numbers', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late SettingsService settings;
    late UserLibrary user;
    late ListeningHistory history;
    await tester.runAsync(() async {
      settings = SettingsService(await SharedPreferences.getInstance());
      (user, history, _) = await open();
    });
    for (var n = 0; n < 12; n++) {
      for (var k = 0; k <= n; k++) {
        history.record(song(n), DateTime(2026, 4, 1 + k));
      }
    }
    late PlayerService player;
    await tester.runAsync(() async {
      player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    });
    addTearDown(player.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<ListeningHistory>.value(value: history),
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
        ChangeNotifierProvider<ArtistImageService>(create: (_) => _NoPhotos()),
      ],
      child: const MaterialApp(home: RecapPage()),
    ));
    await tester.pump();
    expect(find.text('Your 2026 recap'), findsOneWidget);
    // Music behind it: the most played song, not remembered as a play.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(player.previewing, isTrue);
    expect(player.current?.id, 'saavn:11');
    expect(user.recent, isEmpty);
    final slides = RecapPage.slideIds(history.recap(2026)!).length;
    for (var i = 0; i < slides - 1; i++) {
      await tester.tap(find.widgetWithIcon(IconButton, Icons.keyboard_arrow_down_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // The top artist's slide shows the artist, not one of their covers.
      if (i == 2) expect(find.byType(ArtistArtwork), findsWidgets);
    }
    expect(find.text('Your Top Songs 2026'), findsOneWidget);
    expect(find.text('Play top songs'), findsOneWidget);
    // The plain arrows turn the slides. Other keys are left to the app.
    final keys = tester.widgetList<Focus>(find.byType(Focus)).firstWhere((f) => f.autofocus && f.onKeyEvent != null);
    KeyEventResult press(LogicalKeyboardKey key) => keys.onKeyEvent!(
        keys.focusNode!, KeyDownEvent(physicalKey: PhysicalKeyboardKey.keyA, logicalKey: key, timeStamp: Duration.zero));
    expect(press(LogicalKeyboardKey.tab), KeyEventResult.ignored);
    expect(press(LogicalKeyboardKey.arrowLeft), KeyEventResult.handled);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    expect(press(LogicalKeyboardKey.arrowRight), KeyEventResult.ignored);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 400));
    // Here, on Android, they are swiped up and down.
    double page() => tester.widget<PageView>(find.byType(PageView)).controller!.page!;
    expect(tester.widget<PageView>(find.byType(PageView)).scrollDirection, Axis.vertical);
    final before = page();
    await tester.fling(find.byType(PageView), const Offset(0, 400), 1500);
    await tester.pumpAndSettle();
    expect(page(), before - 1);
    // On a small screen a slide shrinks to fit: nothing scrolls, and one
    // swipe turns the page.
    tester.view.physicalSize = const Size(360, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsNothing);
    for (var i = 0; i < slides; i++) {
      final at = page();
      await tester.fling(find.byType(PageView), const Offset(0, -250), 1500);
      await tester.pumpAndSettle();
      expect(page(), at < slides - 1 ? at + 1 : at);
    }
    expect(tester.takeException(), isNull);
    // Leaving puts the quiet back.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect(player.previewing, isFalse);
    expect(player.current, isNull);
    expect(player.playing, isFalse);
  });

  testWidgets('the recap page has no recap of a year that has only just started', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late SettingsService settings;
    late UserLibrary user;
    late ListeningHistory history;
    late PlayerService player;
    await tester.runAsync(() async {
      settings = SettingsService(await SharedPreferences.getInstance());
      (user, history, _) = await open();
      player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    });
    addTearDown(player.dispose);
    final next = RecapPlaylist.latestOut(DateTime.now()) + 1;
    for (var n = 0; n < 12; n++) {
      history.record(song(n), DateTime(next, 1, 1, n));
    }
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<ListeningHistory>.value(value: history),
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
      ],
      child: const MaterialApp(home: RecapPage()),
    ));
    await tester.pump();
    expect(find.text('Your $next recap'), findsNothing);
    expect(find.byType(DropdownButton<int>), findsNothing);
    expect(find.byType(PageView), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a song you pick while the recap’s is being read stays', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late SettingsService settings;
    late UserLibrary user;
    late ListeningHistory history;
    late Directory dir;
    late PlayerService player;
    await tester.runAsync(() async {
      settings = SettingsService(await SharedPreferences.getInstance());
      (user, history, dir) = await open();
      player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    });
    addTearDown(player.dispose);
    // Files here, so each is listened through before it plays.
    Track file(int n) {
      final f = File(p.join(dir.path, '$n.mp3'))..writeAsBytesSync([0]);
      return Track(id: 'local:$n', title: 'File $n', artist: 'Band', origin: TrackOrigin.local, uri: f.path, path: f.path, duration: const Duration(minutes: 3));
    }

    for (var n = 0; n < 12; n++) {
      history.record(file(n), DateTime(2026, 4, 1 + n));
    }
    final waveforms = _SlowWaveforms();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<ListeningHistory>.value(value: history),
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
        ChangeNotifierProvider<ArtistImageService>(create: (_) => _NoPhotos()),
        ChangeNotifierProvider<WaveformService?>.value(value: waveforms),
      ],
      child: const MaterialApp(home: RecapPage()),
    ));
    await tester.pump();
    expect(waveforms.waiting.isCompleted, isFalse);
    await tester.runAsync(() => player.playQueue([song(50)]));
    waveforms.waiting.complete();
    for (var i = 0; i < 2; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.tap(find.widgetWithIcon(IconButton, Icons.keyboard_arrow_down_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(player.previewing, isFalse);
    expect(player.current?.id, 'saavn:50');
    await tester.pumpWidget(const SizedBox());
  });

  test('the recap takes over from your music and gives it back', () async {
    final (user, _, _) = await open();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    addTearDown(player.dispose);
    await player.playQueue([song(1), song(2)]);
    await Future<void>.delayed(Duration.zero);
    expect(player.playing, isTrue);
    await player.preview(song(9), at: const Duration(seconds: 40));
    await Future<void>.delayed(Duration.zero);
    expect(player.current?.id, 'saavn:9');
    await player.endPreview();
    await Future<void>.delayed(Duration.zero);
    expect(player.current?.id, 'saavn:1');
    expect(player.playing, isTrue);

    // A Jam is left alone.
    player.inJam = () => true;
    await player.preview(song(9));
    expect(player.previewing, isFalse);
  });

  test('the top genre’s page plays a song of that genre', () async {
    final (_, history, _) = await open();
    for (var n = 0; n < 12; n++) {
      for (var k = 0; k <= n; k++) {
        history.record(song(n), DateTime(2026, 4, 1 + k));
      }
    }
    final recap = YearRecap.of(2026, [for (var n = 0; n < 12; n++) for (var k = 0; k <= (n < 3 ? 9 : 0); k++) ('saavn:$n', DateTime(2026, 4, 1 + k).millisecondsSinceEpoch)],
        {for (var n = 0; n < 12; n++) 'saavn:$n': song(n)}, genreOf: (t) => [int.parse(t.id.split(':').last) < 3 ? 'Jazz' : 'Pop'])!;
    expect(recap.topGenres.first.name, 'Jazz');
    expect(['saavn:0', 'saavn:1', 'saavn:2'], contains(RecapPage.musicFor(recap, 8)!.id));
  });

  test('the first song, months, the obsession, times of day, decades, sources and the year before', () async {
    Track made(int n, {int? year, TrackOrigin origin = TrackOrigin.saavn, String artist = 'Band'}) => Track(
        id: 'x:$n', title: 'Song $n', artist: artist, year: year, origin: origin, uri: 'https://x.invalid/$n', duration: const Duration(minutes: 3));
    final tracks = {
      for (final t in [
        made(1, year: 1987, origin: TrackOrigin.local, artist: 'Old'),
        made(2, year: 1994),
        made(3, origin: TrackOrigin.remix),
        made(4, artist: 'Gone'),
      ]) t.id: t,
    };
    int at(int y, int m, int d, int h) => DateTime(y, m, d, h).millisecondsSinceEpoch;
    final plays = [
      // The year before, from January: ten plays of an artist since dropped.
      for (var d = 1; d <= 10; d++) ('x:4', at(2025, 1, d, 9)),
      ('x:2', at(2026, 1, 1, 23)),
      // Four times on one Saturday night.
      for (var k = 0; k < 4; k++) ('x:1', at(2026, 3, 7, 22)),
      ('x:2', at(2026, 3, 9, 8)),
      ('x:3', at(2026, 5, 4, 13)),
    ];
    final r = YearRecap.of(2026, plays, tracks)!;
    expect((r.first.id, r.firstAt), ('x:2', DateTime(2026, 1, 1, 23)));
    expect([for (final m in r.months.take(5)) (m.plays, m.artist)], [(1, 'Band'), (0, null), (5, 'Old'), (0, null), (1, 'Band')]);
    expect((r.obsession!.track.id, r.obsession!.plays, r.obsessionDay), ('x:1', 4, DateTime(2026, 3, 7)));
    expect(r.byTimeOfDay, [1, 1, 0, 5]);
    expect((r.weekdayPlays, r.weekendPlays), (3, 4));
    expect(r.decades, [(decade: 1980, plays: 4), (decade: 1990, plays: 2)]);
    expect((r.yearPlays, r.oldest!.id, r.oldestYear), (6, 'x:1', 1987));
    expect([for (final t in r.needYears) t.id], ['x:3']);
    expect([for (final s in r.sources) (s.origin, s.plays)], [(TrackOrigin.local, 4), (TrackOrigin.saavn, 2), (TrackOrigin.remix, 1)]);
    expect(r.remixes.single.track.id, 'x:3');
    expect(r.before!.listened, const Duration(minutes: 30));
    expect(r.before!.newArtists, 2);
    expect(r.before!.found, ['Old', 'Band']);
    expect(r.before!.dropped, ['Gone']);

    // A year recorded only from the autumn is nothing to compare with.
    final late = [for (var d = 1; d <= 20; d++) ('x:4', at(2025, 10, d, 9)), ('x:1', at(2026, 3, 7, 22))];
    final other = YearRecap.of(2026, late, tracks)!;
    expect(other.before, isNull);
    expect(other.obsession, isNull);
  });

  test('each year has colours of its own, the same every time', () {
    final years = [for (var y = 2026; y < 2126; y++) TopSongsArt.scheme(y).join()];
    expect(years.toSet(), hasLength(100));
    expect(TopSongsArt.scheme(2027).join(), years[1]);
  });

  test('a highlight starts just before the loudest part', () {
    final bars = Uint8List(200)..fillRange(0, 200, 100);
    bars.fillRange(100, 110, 255);
    const total = Duration(seconds: 200);
    expect(WaveformService.highlight(bars, total), const Duration(seconds: 95));
    expect(WaveformService.highlight(null, total), const Duration(seconds: 60));
    expect(WaveformService.highlight(null, const Duration(seconds: 20)), Duration.zero);
  });

  test('which song goes with which slide', () async {
    final (_, history, _) = await open();
    for (var n = 0; n < 20; n++) {
      for (var k = 0; k <= n; k++) {
        history.record(song(n, artist: n.isEven ? 'Even' : 'Odd', album: 'A$n'), DateTime(2026, 4, 1 + k));
      }
    }
    final recap = history.recap(2026)!;
    String? id(int slide) => RecapPage.musicFor(recap, slide)?.id;
    // No song twice, and the top songs' page has the top song.
    final all = RecapPage.soundtrack(recap);
    expect(all.keys.toSet(), RecapPage.slideIds(recap).toSet());
    expect({for (final t in all.values) t.id}, hasLength(all.length));
    // The top songs' page has one of the five it lists or close to it.
    expect([for (final s in recap.topSongs.take(8)) s.track.id], contains(id(3)));
    expect(recap.monthSongs, contains(RecapPage.musicFor(recap, 6)));
    // One that can't play is passed over for another that fits.
    final without = RecapPage.soundtrack(recap, can: (t) => t.id != all[2]!.id);
    expect(without[2]!.id, isNot(all[2]!.id));
    expect(Track.primaryArtist(without[2]!.artist), 'Odd');
    // The top artist's own song, the second artist's, an album's.
    expect(Track.primaryArtist(RecapPage.musicFor(recap, 2)!.artist), 'Odd');
    expect(Track.primaryArtist(RecapPage.musicFor(recap, 4)!.artist), 'Even');
    expect(id(5), isNotNull);
    // The page's position is not the slide: albums and genres may be missing.
    expect(RecapPage.slideIds(recap), [0, 1, 9, 2, 3, 4, 5, 10, 6, 12, 14, 7]);
    expect(id(9), recap.first.id);
  });
}

class _SlowWaveforms extends ChangeNotifier implements WaveformService {
  final waiting = Completer<void>();
  @override
  Future<Uint8List?> read(String id, String path, Duration duration) => waiting.future.then((_) => null);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoPhotos extends ChangeNotifier implements ArtistImageService {
  @override
  String? cachedPathFor(String name) => null;
  @override
  String? pathFor(String name) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
