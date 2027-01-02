import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/now_playing.dart';
import 'package:arion/ui/widgets/artwork.dart';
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
}

/// Lyrics for the song playing, or none.
String? words;

class _NoLyrics extends ChangeNotifier implements LyricsService {
  @override
  Lyrics? cached(Track t) => words == null ? null : Lyrics(plain: words);
  @override
  bool knownMissing(Track t) => true;
  @override
  bool isLoading(Track t) => false;
  @override
  bool justFailed(Track t) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A library that knows the picture inside every song's file.
class _WithPictures extends LibraryService {
  _WithPictures(super.user, this.picture);
  final String picture;
  @override
  Track resolveForDisplay(Track track) => super.resolveForDisplay(track).copyWith(artPath: picture);
}

/// Tells of no length when a song is closed, as the real one does.
class _Closing extends _Quiet {
  @override
  Future<void> stop() async {
    durationController.add(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  testWidgets('the skip button slides the next cover in, and the length never drops to zero', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-skip-slide');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final engine = _Closing();
    final player = PlayerService(user, resolver, player: Player(platformPlayer: engine));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    Track song(String id) => Track(id: 'link:$id', title: 'Song $id', artist: 'Band', duration: const Duration(minutes: 3), origin: TrackOrigin.link, uri: 'https://a.invalid/$id.mp3');
    await tester.runAsync(() => player.playQueue([song('a'), song('b'), song('c')]));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
        ChangeNotifierProvider.value(value: DownloadService(resolver)),
      ],
      child: const MaterialApp(home: NowPlayingPage()),
    ));
    await tester.pump();
    double left(String id) => tester.getTopLeft(find.byWidgetPredicate((w) => w is Artwork && w.track?.id == 'link:$id')).dx;
    // The next one waits just outside the screen.
    expect([left('a'), left('b')], [24, 24 + 390]);
    // The engine has told how long the song playing is.
    // ignore: invalid_use_of_protected_member
    engine.durationController.add(const Duration(minutes: 3));
    await tester.pump();
    final lengths = <Duration>[];
    player.addListener(() => lengths.add(player.duration));
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Next'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(player.current?.id, 'link:b');
    await tester.pump(const Duration(milliseconds: 160));
    expect(left('b'), inExclusiveRange(24, 24 + 390));
    expect(left('b') - left('a'), moreOrLessEquals(390, epsilon: 0.01));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect([left('a'), left('b'), left('c')], [24 - 390, 24, 24 + 390]);
    expect(lengths, isNotEmpty);
    expect(lengths, everyElement(const Duration(minutes: 3)));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('a Musify song whose file has a picture doesn’t wait for a large one', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-own-cover');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    await tester.runAsync(() => player.playQueue([Track(id: 'musify:1', title: 'Made Up Song', artist: 'Made Up Band', origin: TrackOrigin.musify, uri: 'https://a.invalid/a.mp3')]));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider<LibraryService>.value(value: _WithPictures(user, '${dir.path}/cover.jpg')),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
        ChangeNotifierProvider.value(value: DownloadService(resolver)),
      ],
      child: const MaterialApp(home: NowPlayingPage()),
    ));
    // The very first frame.
    expect(find.byWidgetPredicate((w) => w is Artwork && w.radius == 28 && w.track != null), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('the player’s controls fit a narrow phone, for songs and podcasts', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-narrow-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);

    for (final origin in [TrackOrigin.saavn, TrackOrigin.podcast]) {
      await tester.runAsync(() => player.playQueue([Track(id: '${origin.name}:a', title: 'Song', artist: 'Band', origin: origin, uri: 'https://a.invalid/a.mp3')]));
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
          ChangeNotifierProvider.value(value: DownloadService(resolver)),
          ChangeNotifierProvider.value(value: PodcastLibrary(File('${dir.path}/podcasts.json'))),
        ],
        // As in the app.
        child: MaterialApp(theme: ThemeData(useMaterial3: true, visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap), home: const NowPlayingPage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull, reason: origin.name);
      expect(tester.getRect(find.byTooltip('Shuffle')).left, greaterThanOrEqualTo(24), reason: origin.name);
      expect(tester.getRect(find.byTooltip('Repeat')).right, lessThanOrEqualTo(336), reason: origin.name);
      // On a phone: one ⋮ at the top right, no lyrics or sleep buttons there.
      expect(find.byTooltip('Lyrics'), findsNothing);
      // Spotify's row under the controls: devices, share, queue.
      final row = [for (final tip in ['Devices', 'Share', 'Queue']) tester.getCenter(find.byTooltip(tip))];
      expect(row.map((o) => o.dy).toSet(), hasLength(1));
      expect(row[0].dx < row[1].dx && row[1].dx < row[2].dx, isTrue);
      expect(find.textContaining('Queue'), findsNothing);
      expect(find.byTooltip('Sleep timer'), findsNothing);
      final menu = find.byIcon(Icons.more_vert_rounded);
      expect(menu, findsOneWidget);
      expect(tester.getRect(menu).center.dy, lessThan(60));
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Sleep timer'), findsOneWidget);
      await tester.tapAt(const Offset(180, 20));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('on a phone a station shows its genres under its name and its country, smaller, above LIVE', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-station-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    Future<void> show(String about) async {
      await tester.runAsync(() => player.playQueue([Track(id: 'radio:$about', title: 'Station', artist: about, origin: TrackOrigin.radio, uri: 'https://a.invalid/live')]));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
          ChangeNotifierProvider.value(value: DownloadService(resolver)),
        ],
        child: const MaterialApp(home: NowPlayingPage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull, reason: about);
    }

    Finder line(String text) => find.text(text, findRichText: true);
    await show('The United States Of America • News, Talk');
    final name = tester.getRect(line('Station').last), genres = tester.getRect(line('News, Talk').first);
    final country = tester.getRect(line('The United States Of America').first), live = tester.getRect(find.text('LIVE'));
    expect(genres.top, greaterThanOrEqualTo(name.bottom));
    expect(country.top, greaterThanOrEqualTo(genres.bottom));
    expect(live.top, greaterThan(country.bottom));
    expect(country.height, lessThan(genres.height));
    expect({name.left, genres.left, country.left}, hasLength(1));

    // Only one of the two: it stays under the name.
    for (final only in ['Germany', 'Radio']) {
      await show(only);
      expect(tester.getRect(line(only).first).top, closeTo(genres.top, 12));
    }

    // On a computer both stay on one line.
    tester.view.physicalSize = const Size(1400, 900);
    await show('Germany • News, Talk');
    expect(line('Germany • News, Talk'), findsWidgets);
    expect(line('Germany'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('on a phone the player is pulled down by its cover or its top bar', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-pulled-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'Song', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
        ChangeNotifierProvider.value(value: DownloadService(resolver)),
      ],
      child: MaterialApp(navigatorKey: key, home: const Text('home')),
    ));
    final page = find.byType(NowPlayingPage);
    for (final from in [find.byWidgetPredicate((w) => w is Artwork && w.radius == 28), find.text('NOW PLAYING')]) {
      NowPlayingPage.open(key.currentState!);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.getTopLeft(page).dy, 0);
      final finger = await tester.startGesture(tester.getCenter(from));
      for (var i = 0; i < 10; i++) {
        await finger.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.getTopLeft(page).dy, inInclusiveRange(340, 401));
      await finger.up();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(page, findsNothing);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('on a phone the player scrolls only when there are lyrics below it', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-still-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'Song', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));
    for (final lyrics in [null, 'one\ntwo']) {
      words = lyrics;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
          ChangeNotifierProvider.value(value: DownloadService(resolver)),
        ],
        child: const MaterialApp(home: NowPlayingPage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      final scroll = tester.state<ScrollableState>(find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down));
      expect(scroll.position.maxScrollExtent, lyrics == null ? 0 : greaterThan(0), reason: '$lyrics');
    }
    words = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('the large player on desktop stays put when lyrics appear, unless switched off', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-steady-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'Song', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));

    Future<double> titleTop(String? lyrics, {String title = 'Song'}) async {
      words = lyrics;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
          ChangeNotifierProvider.value(value: DownloadService(resolver)),
        ],
        child: const MaterialApp(home: NowPlayingPage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      return tester.getTopLeft(find.text(title)).dy;
    }

    const long = 'one\ntwo\nthree\nfour';
    final still = await titleTop(null);
    expect(await titleTop(long), still);
    settings.steadyPlayer = false;
    expect(await titleTop(long), lessThan(await titleTop(null)));
    settings.steadyPlayer = true;
    // A long title that wraps doesn't push the controls down either.
    Future<double> playTop(String title) async {
      await tester.runAsync(() => player.playQueue([Track(id: 'saavn:b', title: title, artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/b.mp3')]));
      await titleTop(null, title: title);
      return tester.getTopLeft(find.byTooltip('Shuffle')).dy;
    }
    final short = await playTop('Song');
    expect(await playTop('A very long song title that is surely long enough to wrap onto a second line in the large player, really'), short);
    settings.steadyPlayer = false;
    expect(await playTop('A very long song title that is surely long enough to wrap onto a second line in the large player, really'), greaterThan(await playTop('Song')));
    words = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('the large player on desktop fits its lyrics to the window instead of scrolling', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-fitting-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'Song', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));
    words = 'one\ntwo\nthree\nfour\nfive';

    for (final steady in [true, false]) {
      settings.steadyPlayer = steady;
      for (final (height, lyrics) in [(900.0, true), (700.0, true), (650.0, true), (540.0, false), (420.0, false)]) {
        tester.view.physicalSize = Size(1400, height);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: user),
            ChangeNotifierProvider<PlayerService>.value(value: player),
            ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
            ChangeNotifierProvider.value(value: DownloadService(resolver)),
          ],
          child: const MaterialApp(home: NowPlayingPage()),
        ));
        await tester.pump(const Duration(seconds: 1));
        final reason = '$height, steady: $steady';
        expect(find.textContaining('QUEUE'), findsOneWidget, reason: reason);
        expect(tester.takeException(), isNull, reason: reason);
        expect(find.text('Lyrics'), lyrics ? findsOneWidget : findsNothing, reason: reason);
        if (lyrics) {
          // As tall as its words, however much room there is.
          final card = find.ancestor(of: find.text('Lyrics'), matching: find.byType(InkWell));
          final words = find.textContaining('one\ntwo');
          expect(tester.getRect(card).bottom - tester.getRect(words).bottom, lessThan(17), reason: reason);
        }
        if (height >= 540) {
          final scrolls = tester.stateList<ScrollableState>(find.byType(Scrollable)).where((s) => s.position.axis == Axis.vertical && s.position.maxScrollExtent > 0);
          expect(scrolls, isEmpty, reason: reason);
        }
      }
    }
    words = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });

  testWidgets('a self-titled album is shown in the player, a podcast’s show is not shown twice', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-selftitled');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    final player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);

    for (final (origin, shown) in [(TrackOrigin.saavn, 1), (TrackOrigin.podcast, 0)]) {
      await tester.runAsync(() => player.playQueue([
            Track(id: '${origin.name}:a', title: 'Hide Away', artist: 'Daya', album: 'Daya', origin: origin, uri: 'https://a.invalid/a.mp3'),
          ]));
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: user),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
          ChangeNotifierProvider.value(value: DownloadService(resolver)),
        ],
        child: MaterialApp(theme: ThemeData(useMaterial3: true, visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap), home: const NowPlayingPage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      // Artist plus album for a song; only the show for a podcast.
      expect(find.text('Daya'), findsNWidgets(1 + shown), reason: origin.name);
    }
    // The album has a line of its own below the artists, and both start where
    // the title does.
    await tester.runAsync(() => player.playQueue([
          Track(id: 'saavn:b', title: 'Song', artist: 'First Singer, Second Singer', album: 'A Long Album Name, Volume Three', origin: TrackOrigin.saavn, uri: 'https://a.invalid/b.mp3'),
        ]));
    await tester.pump(const Duration(seconds: 1));
    final artists = tester.getRect(find.textContaining('First Singer', findRichText: true).first);
    final album = tester.getRect(find.text('A Long Album Name, Volume Three').first);
    expect(album.top, greaterThanOrEqualTo(artists.bottom));
    expect(album.left, artists.left);
    expect(find.text(' • '), findsNothing);
    // Both the album's line and the cover's corners are yours to choose.
    double corner() => tester
        .widget<ClipRRect>(find.descendant(of: find.byWidgetPredicate((w) => w is Artwork && w.radius == 28 && w.track?.id == 'saavn:b'), matching: find.byType(ClipRRect)).first)
        .borderRadius
        .resolve(TextDirection.ltr)
        .topLeft
        .x;
    expect(corner(), 28);
    settings
      ..squareCovers = true
      ..albumInPlayer = false;
    await tester.pump();
    expect(corner(), 0);
    expect(find.text('A Long Album Name, Volume Three'), findsNothing);
    settings
      ..squareCovers = false
      ..albumInPlayer = true;
    await tester.pump();
    // A song you added isn't from the playlist it plays in between.
    await tester.runAsync(() => player.playQueue([player.current!], from: 'Road trip'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Road trip'), findsOneWidget);
    player.addToQueue(player.current!.copyWith(id: 'saavn:added'));
    await tester.runAsync(player.next);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Road trip'), findsNothing);
    expect(find.text('Queue'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
  });
}
