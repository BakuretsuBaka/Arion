import 'dart:convert';
import 'dart:io';

import 'package:arion/services/listening_history.dart';
import 'package:arion/core/external_track.dart';
import 'package:arion/core/remix.dart';
import 'package:arion/core/song_identity.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/services/user_library.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/audio_lab_page.dart';
import 'package:arion/ui/edit_track_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:provider/provider.dart';

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration(pitch: false));
  void reportLength(Duration d) => durationController.add(d);
  void reportPlace(Duration d) => positionController.add(d);
  Media? opened;
  var queued = 0;
  double rate = 1;
  final rates = <double>[];
  final seeks = <Duration>[];

  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opened = playable as Media;
    queued = 1;
    playingController.add(play);
  }

  @override
  Future<void> add(Media media) async => queued++;
  @override
  Future<void> remove(int index) async => queued--;
  @override
  Future<void> setRate(double value) async => rates.add(rate = value);
  @override
  Future<void> setVolume(double value) async {}
  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);
  @override
  Future<void> play() async => playingController.add(true);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> playOrPause() async => playingController.add(!state.playing);
}

const song = Duration(minutes: 3);

Track original(String n) => Track(
  id: 'saavn:$n',
  title: n,
  artist: 'Made Up Band',
  album: 'Made Up Album',
  origin: TrackOrigin.saavn,
  uri: 'https://example.invalid/$n.mp3',
  duration: song,
);

const fx = RemixFx(speed: 1.25, preservePitch: false, pitch: 2, reverb: 0.5, bass: 6, trimStart: Duration(seconds: 10), trimEnd: Duration(seconds: 110));

Track remixOf(Track source, {RemixFx effects = fx, String id = 'remix:abc123', String? title}) => Track(
  id: id,
  title: title ?? '${source.title} (Remix)',
  artist: source.artist,
  album: source.album,
  origin: TrackOrigin.remix,
  duration: effects.lengthOf(source.duration!),
  remix: Remix(source, effects),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(Directory, UserLibrary)> library() async {
    final dir = await Directory.systemTemp.createTemp('arion_remix');
    final user = await UserLibrary.load(directory: dir);
    addTearDown(() async {
      await user.flush();
      user.dispose();
      await dir.delete(recursive: true);
    });
    return (dir, user);
  }

  test('a remix keeps its own time', () {
    expect(fx.lengthOf(song), const Duration(seconds: 80));
    expect(fx.toSource(const Duration(seconds: 8)), const Duration(seconds: 20));
    expect(fx.fromSource(const Duration(seconds: 20)), const Duration(seconds: 8));
    expect(fx.fromSource(const Duration(seconds: 2)), Duration.zero);
    const fades = RemixFx(fadeIn: Duration(seconds: 4), fadeOut: Duration(seconds: 4));
    expect(fades.fadeAt(const Duration(seconds: 1), song), 0.25);
    expect(fades.fadeAt(const Duration(seconds: 60), song), 1);
    expect(fades.fadeAt(song - const Duration(seconds: 2), song), 0.5);
  });

  test('filters are only there for what was changed', () {
    expect(audioFilterGraph(fx: const RemixFx()), '');
    final graph = audioFilterGraph(eq: [3, 0, 0, 0, 0], fx: fx);
    expect(graph, contains('asetrate='));
    // The engine's clock stays on the original: the times are moved the other
    // way before the rate moves them.
    expect(graph, matches(RegExp(r'asetpts=PTS\*([0-9.]+),asetrate=(\d+),')));
    final moved = RegExp(r'PTS\*([0-9.]+),asetrate=(\d+),').firstMatch(graph)!;
    expect(48000 * double.parse(moved[1]!), closeTo(int.parse(moved[2]!), 1));
    expect(graph, contains('equalizer=f=60:'));
    expect(graph, contains('equalizer=f=100:t=o:w=2:g=6'));
    expect(graph, contains('aecho='));
    expect(graph.indexOf('atempo'), lessThan(graph.indexOf('aecho')));
  });

  test('values from a file are held to their ranges', () {
    final read = RemixFx.fromJson({'speed': 99, 'pitch': -99, 'reverb': 'much', 'bass': 500, 'startMs': -5, 'endMs': 0, 'fadeInMs': 999999});
    expect([read.speed, read.pitch, read.reverb, read.bass, read.trimStart, read.trimEnd, read.fadeIn],
        [RemixFx.maxSpeed, -12, 0, RemixFx.maxTone, Duration.zero, null, RemixFx.maxFade]);
  });

  test('saving, editing and deleting leave the original alone', () async {
    final (dir, user) = await library();
    final source = original('one');
    user.toggleLike(source);
    user.saveRemix(remixOf(source));
    user.toggleLike(user.remixes.single);
    user.saveRemix(remixOf(source, effects: const RemixFx(speed: 0.8), title: 'Night version'));
    await user.flush();

    final again = await UserLibrary.load(directory: dir);
    addTearDown(again.dispose);
    final saved = again.remixes.single;
    expect([saved.title, saved.remix!.fx.speed, saved.remix!.source.id], ['Night version', 0.8, source.id]);
    expect(again.stored(source.id)!.title, 'one');
    expect(again.stored(source.id)!.remix, isNull);
    expect(again.isLiked(saved), isTrue);
    expect(LibraryService(again).tracks.map((t) => t.id), containsAll([source.id, saved.id]));

    again.deleteRemix(saved.id);
    expect(again.remixes, isEmpty);
    expect(again.likedIds, [source.id]);
    await again.flush();
  });

  test('a remix nobody liked is still in the library', () async {
    final (dir, user) = await library();
    user.saveRemix(remixOf(original('one')));
    await user.flush();
    final again = await UserLibrary.load(directory: dir);
    addTearDown(again.dispose);
    expect(LibraryService(again).tracks.single.id, 'remix:abc123');
  });

  testWidgets('a remix’s tags are edited in Arion, not in its original', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = Directory.systemTemp.createTempSync('arion_remix_tags');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Engine()));
    final remix = remixOf(original('one'));
    user.saveRemix(remix);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsService>.value(value: settings),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<LibraryService>.value(value: LibraryService(user)),
      ],
      child: MaterialApp(home: Builder(builder: (c) => TextButton(onPressed: () => editTrackMetadata(c, remix, ''), child: const Text('edit')))),
    ));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), 'Renamed');
    await tester.enterText(find.byType(TextFormField).at(3), 'Phonk');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final saved = user.remixes.single;
    expect((saved.title, saved.remix!.fx, saved.remix!.source.title), ('Renamed', fx, 'one'));
    expect(saved.genres, ['Phonk']);
    await tester.pumpWidget(const SizedBox());
    player.dispose();
    await tester.pump(const Duration(minutes: 1));
  });

  test('a remix is never taken for its original', () async {
    final (_, user) = await library();
    final source = original('one');
    // Named and timed like the original, as far as anything can tell.
    final twin = remixOf(source, effects: const RemixFx(reverb: 1), title: 'one');
    expect(user.sameSong(source, twin), isFalse);
    expect(SongIdentity.merge([source, twin], const {}), isEmpty);
    user.saveRemix(twin);
    user.toggleLike(source);
    expect(user.isLiked(twin), isFalse);
    user.toggleLike(source);
    user.toggleLike(twin);
    expect(user.isLiked(source), isFalse);
    // Its code says it is a remix, so it doesn't pass for the original.
    expect(SongCode.decode(songCode(twin, null))!.fx, twin.remix!.fx);
  });

  test('shared and backed up remixes keep their effects, and never a file path', () async {
    final (_, user) = await library();
    final shared = remixOf(original('one'));
    final read = trackFromExternalJson(jsonDecode(jsonEncode(shared.toPortableJson())))!;
    expect(read.remix!.fx, fx);
    expect(read.remix!.source.id, 'saavn:one');

    final mine = Track(id: 'local:/home/someone/Music/secret.mp3', title: 'Mine', origin: TrackOrigin.local, uri: '/home/someone/Music/secret.mp3', path: '/home/someone/Music/secret.mp3', duration: song);
    user.saveRemix(remixOf(mine, id: 'remix:feed01'));
    final backup = jsonEncode(await user.exportData());
    expect(backup, isNot(contains('secret.mp3')));

    final (_, other) = await library();
    other.findByFingerprint = (f) => f == Remix.fingerprint(mine.id) ? mine : null;
    await other.importData(jsonDecode(backup) as Map<String, dynamic>);
    final restored = other.remixes.single;
    expect(restored.remix!.fx, fx);
    expect(other.sourceOf(restored).path, mine.path);

    expect(trackFromExternalJson({...shared.toPortableJson(), 'id': 'saavn:one'}), isNull);
    expect(trackFromExternalJson({'id': 'remix:abc123', 'origin': 'remix'}), isNull);
    expect(
      trackFromExternalJson({'id': 'remix:abc123', 'origin': 'remix', 'remix': {'source': {'id': 'local:/etc/passwd', 'origin': 'local'}, 'fx': {}}}),
      isNull,
    );
  });

  test('remixes reach your other device, changes and deletions included', () async {
    final (_, here) = await library();
    final (_, there) = await library();
    Future<void> sync() async {
      final before = there.syncState((id) => id, {});
      await there.applySync(before, here.syncState((id) => id, {}), local: (id) => id, out: (id) => id, find: (_) => null, picture: (_) async => null);
    }

    here.saveRemix(remixOf(original('one')));
    await sync();
    expect(there.remixes.single.remix!.fx, fx);
    here.saveRemix(remixOf(original('one'), effects: const RemixFx(bass: 3)));
    await sync();
    expect(there.remixes.single.remix!.fx.bass, 3);
    here.deleteRemix('remix:abc123');
    await sync();
    expect(there.remixes, isEmpty);
  });

  test('a remix of your file stays on each device’s own copy of it, liked and played', () async {
    final (_, here) = await library();
    final (_, there) = await library();
    Track file(String path) => Track(id: 'local:$path', title: 'Mine', artist: 'Me', origin: TrackOrigin.local, uri: path, path: path, duration: song);
    // What DeviceSync does with the ids, for one file both know as 'file:abc'.
    String? Function(String) out(String path) => (id) => id == 'local:$path' ? 'file:abc' : id.startsWith('local:') ? null : id;
    String? Function(String) into(String? path) => (sent) => sent == 'file:abc' ? (path == null ? null : 'local:$path') : sent;
    var base = <String, Object?>{};
    Future<void> sync(UserLibrary from, String fromPath, UserLibrary to, String? toPath) async {
      final state = (jsonDecode(jsonEncode(from.syncState(out(fromPath), {}))) as Map).cast<String, Object?>();
      expect(state.keys.where((k) => k.startsWith('track:remix:')), isEmpty);
      base = to.syncState(out(toPath ?? '/none'), {});
      await to.applySync(base, state, local: into(toPath), out: out(toPath ?? '/none'), find: (_) => null, picture: (_) async => null);
    }

    String source(UserLibrary u) => u.remixes.single.remix!.source.id;
    final made = remixOf(file('/a/mine.mp3'), id: 'remix:feed02');
    here.saveRemix(made);
    here.toggleLike(made);
    // The file hasn't arrived there yet.
    await sync(here, '/a/mine.mp3', there, null);
    expect(source(there), 'file:abc');
    expect(there.isLiked(there.remixes.single), isTrue);
    expect(there.syncState(out('/none'), {})['remix:remix:feed02'].toString(), contains('file:abc'));
    // Now it has.
    there.resolveRemixFiles(into('/b/mine.mp3'), ['abc']);
    expect(source(there), 'local:/b/mine.mp3');
    expect(there.sourceOf(there.remixes.single).uri, '/b/mine.mp3');

    here.saveRemix(remixOf(file('/a/mine.mp3'), id: 'remix:feed02', effects: const RemixFx(bass: 4)));
    await sync(here, '/a/mine.mp3', there, '/b/mine.mp3');
    expect([source(there), there.remixes.single.remix!.fx.bass], ['local:/b/mine.mp3', 4]);
    await sync(there, '/b/mine.mp3', here, '/a/mine.mp3');
    expect(source(here), 'local:/a/mine.mp3');

    // One left detached by 1.22.0 finds its file again.
    final (_, old) = await library();
    old.saveRemix(remixOf(Track(id: Remix.fingerprint('file:abc'), title: 'Mine', origin: TrackOrigin.local, duration: song), id: 'remix:feed03'));
    old.resolveRemixFiles(into('/c/mine.mp3'), ['abc']);
    expect(source(old), 'local:/c/mine.mp3');
  });

  test('overlapping fades work one on top of the other, as in the saved file', () {
    const fades = RemixFx(fadeIn: Duration(seconds: 10), fadeOut: Duration(seconds: 10));
    expect(fades.fadeAt(const Duration(seconds: 5), const Duration(seconds: 10)), 0.25);
    // A fade out longer than the remix takes all of it.
    expect(fades.fadeAt(const Duration(seconds: 2), const Duration(seconds: 4)), closeTo(0.2 * 0.5, 1e-9));
  });

  test('a Jam says what a remix is made of', () {
    final song = JamTrack.fromJson({
      'id': 'remix:abc123',
      'title': 'one (Remix)',
      'artist': 'Made Up Band',
      'original': {'id': 'saavn:one', 'title': 'one', 'artist': 'Made Up Band'},
      'fx': {'speed': 1.25},
    })!;
    expect(song.original!.id, 'saavn:one');
    // One level deep only, however much a guest or host sends.
    final nested = {...song.toJson(), 'original': song.toJson()};
    expect(JamTrack.fromJson(nested)!.original, isNull);
    expect(RemixFx.fromJson(song.toJson()['fx']).speed, 1.25);
  });

  test('a song paused when its artist was blocked doesn’t come back', () async {
    final (_, user) = await library();
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    addTearDown(player.dispose);
    final other = original('b').copyWith(artist: 'Someone Else');
    await player.playQueue([original('a'), other], shuffled: false);
    await pumpEventQueue();
    await player.pause();
    await pumpEventQueue();

    user.setBlocked('Made Up Band', true);
    await player.blocksChanged();
    await pumpEventQueue();
    expect(player.playing, isFalse, reason: 'blocking alone starts nothing');

    await player.play();
    await pumpEventQueue();
    expect([player.current!.id, player.playing], [other.id, true]);
  });

  test('effects come on with a remix and go with the next song', () async {
    final (_, user) = await library();
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(configuration: const PlayerConfiguration(pitch: false), platformPlayer: engine))
      ..gapless = true;
    addTearDown(player.dispose);
    await player.setSpeed(1.5);
    final remix = remixOf(original('one'));
    user.saveRemix(remix);

    await player.playQueue([original('a'), remix, original('b')], shuffled: false);
    await pumpEventQueue();
    expect(engine.rate, 1.5);
    expect(engine.queued, 1, reason: 'a remix must not be queued ahead without its effects');

    await player.next();
    await pumpEventQueue();
    expect(engine.rate, 1.25);
    expect(engine.opened!.uri, 'https://example.invalid/one.mp3');
    expect([engine.opened!.start, engine.opened!.end], [const Duration(seconds: 10), const Duration(seconds: 110)]);
    engine.reportLength(song);
    engine.reportPlace(const Duration(seconds: 35));
    await pumpEventQueue();
    expect([player.duration, player.position], [const Duration(seconds: 80), const Duration(seconds: 20)]);
    await player.seek(const Duration(seconds: 40));
    expect(engine.seeks.last, const Duration(seconds: 60));
    expect(engine.queued, 1);

    await player.next();
    await pumpEventQueue();
    expect(engine.rate, 1.5);
    expect([engine.opened!.start, engine.opened!.end], [null, null]);
    engine.reportLength(song);
    await pumpEventQueue();
    expect(player.duration, song);

    // Flipping "Preserve pitch" alone is heard: the engine needs a new speed.
    engine.rates.clear();
    await player.setPreservePitch(false);
    expect(engine.rates, [1.500001, 1.5]);
    await player.setPreservePitch(false);
    expect(engine.rates, hasLength(2));
  });

  test('a remix’s listening time is the time it took, whatever its speed', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final (dir, user) = await library();
    final history = await ListeningHistory.load(File('${dir.path}/plays.json'));
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Engine()));
    final counter = PlayCounter(player, settings, history);
    addTearDown(() async {
      counter.dispose();
      player.dispose();
      await history.flush();
    });
    await player.playQueue([remixOf(original('one'), effects: const RemixFx(speed: 2))]);
    await pumpEventQueue();
    for (var s = 0; s <= 40; s++) {
      player.position = Duration(seconds: s);
    }
    final play = (history.toSync((id) => id)['plays'] as List).single as List;
    expect(play[2], closeTo(40000, 1000));
  });

  test('a change saved while a remix is queued is what plays', () async {
    final (_, user) = await library();
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    addTearDown(player.dispose);
    final old = remixOf(original('one'));
    user.saveRemix(remixOf(original('one'), effects: const RemixFx(speed: 0.75)));
    await player.playQueue([old]);
    await pumpEventQueue();
    expect(engine.rate, 0.75);
  });

  test('Audio Lab previews a draft and gives your queue back', () async {
    final (_, user) = await library();
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    addTearDown(player.dispose);
    await player.playQueue([original('a'), original('b')], shuffled: false);
    await pumpEventQueue();

    await player.preview(remixOf(original('one'), effects: const RemixFx(speed: 1.25)));
    await pumpEventQueue();
    expect([player.previewing, engine.rate], [true, 1.25]);
    await player.updatePreview(remixOf(original('one'), effects: const RemixFx(speed: 0.5)));
    await pumpEventQueue();
    expect(engine.rate, 0.5);
    expect(user.remixes, isEmpty);

    await player.endPreview();
    await pumpEventQueue();
    expect([player.previewing, player.current!.title, engine.rate], [false, 'a', 1]);

    // Paused before: the draft's effects still come off.
    await player.pause();
    await pumpEventQueue();
    await player.preview(remixOf(original('one'), effects: const RemixFx(speed: 1.25)));
    await pumpEventQueue();
    expect(player.clockRate, 1);
    await player.endPreview();
    await pumpEventQueue();
    expect([engine.rate, player.playing], [1, false]);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('the editor changes, saves and reopens a remix on a narrow screen', (tester) async {
    tester.view
      ..physicalSize = const Size(360, 760)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Directory dir;
    late UserLibrary user;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('arion_remix_ui');
      user = await UserLibrary.load(directory: dir);
    });
    final songs = LibraryService(user);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Engine()));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<UserLibrary>.value(value: user),
        ChangeNotifierProvider<LibraryService>.value(value: songs),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openInAudioLab(context, user.remixes.firstOrNull ?? original('one')),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    Future<void> open() async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.tap(find.text('Nightcore'));
    await tester.pumpAndSettle();
    expect(find.text('1.25×'), findsOneWidget);
    // Tapped again, the preset goes; once more brings it back.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Nightcore'));
    await tester.pumpAndSettle();
    expect(find.text('1.25×'), findsNothing);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Nightcore')).selected, isFalse);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Nightcore'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save').last);
    await settle(tester);
    final saved = user.remixes.single;
    expect([saved.title, saved.remix!.fx.speed, saved.duration], ['one (Nightcore)', 1.25, const Duration(seconds: 144)]);

    expect(find.byType(RemixEditor), findsNothing);

    await open();
    expect(find.text('1.25×'), findsOneWidget);
    // A saved remix can be liked and added to playlists from here.
    expect(find.byTooltip('Add to playlist'), findsOneWidget);
    // The play button's icon stands out on it rather than taking the row's grey.
    final play = find.descendant(of: find.byType(ListTile).first, matching: find.byWidgetPredicate((w) => w is Icon && (w.icon == Icons.pause_rounded || w.icon == Icons.play_arrow_rounded)));
    expect(IconTheme.of(tester.element(play)).color, Theme.of(tester.element(play)).colorScheme.onPrimary);
    await tester.tap(find.byTooltip('Save to Liked Songs'));
    await settle(tester);
    expect(user.isLiked(saved), isTrue);
    await tester.tap(find.text('Reset all'));
    await tester.pumpAndSettle();
    expect(find.text('1.00×'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Fade out'), 300, scrollable: find.byType(Scrollable).first);

    await tester.pumpWidget(const SizedBox());
    player.dispose();
    songs.dispose();
    // The library's delayed write runs on the test's clock, its files don't.
    await settle(tester);
    user.dispose();
    await tester.runAsync(() => dir.delete(recursive: true));
  });
}
