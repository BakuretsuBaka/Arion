import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/network_status.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/now_playing.dart';
import 'package:arion/ui/widgets/mini_player.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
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

class _NoLyrics extends ChangeNotifier implements LyricsService {
  @override
  Lyrics? cached(Track t) => null;
  @override
  bool knownMissing(Track t) => true;
  @override
  bool isLoading(Track t) => false;
  @override
  bool justFailed(Track t) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sync extends ChangeNotifier implements DeviceSyncService {
  @override
  final devices = [PairedDevice('a', 'Desk computer', 'k', 'h', 1)];
  @override
  PairedDevice? get playingElsewhere => devices.where((d) => d.playing).firstOrNull;
  void tell(bool playing) {
    devices.single.playing = playing;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SettingsService settings;
  late PlayerService player;
  late NetworkStatus network;
  late _Sync sync;
  final changes = StreamController<List<ConnectivityResult>>.broadcast();
  var now = [ConnectivityResult.wifi];

  Future<void> show(WidgetTester tester, Widget home, {bool song = true}) async {
    final dir = Directory.systemTemp.createTempSync('arion-network-line');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    player = PlayerService(user, resolver, player: Player(platformPlayer: _Quiet()));
    now = [ConnectivityResult.wifi];
    network = NetworkStatus(changes: changes.stream, check: () async => now);
    sync = _Sync();
    addTearDown(network.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 700);
    addTearDown(tester.view.reset);
    if (song) {
      await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'My own song', artist: 'Me', origin: TrackOrigin.saavn, uri: 'https://a.invalid/a.mp3')]));
    }
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider(create: (_) => LibraryService(user)),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<NetworkStatus?>.value(value: network),
        ChangeNotifierProvider<DeviceSyncService?>.value(value: sync),
        ChangeNotifierProvider<LyricsService>.value(value: _NoLyrics()),
        ChangeNotifierProvider(create: (_) => DownloadService(resolver)),
      ],
      child: MaterialApp(home: home),
    ));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> goTo(WidgetTester tester, ConnectivityResult to, {Duration wait = const Duration(seconds: 4)}) async {
    now = [to];
    changes.add(now);
    await tester.pump(wait);
    await tester.pump();
  }

  for (final song in [true, false]) {
    testWidgets('no internet is said, with a way into Offline mode and back out (${song ? 'with' : 'without'} a song)', (tester) async {
      await show(tester, const Scaffold(bottomNavigationBar: MiniPlayer()), song: song);
      expect(find.text('No internet'), findsNothing);
      // From Wi-Fi to mobile data there is a moment without either.
      await goTo(tester, ConnectivityResult.none, wait: const Duration(seconds: 1));
      await goTo(tester, ConnectivityResult.mobile);
      expect(find.text('No internet'), findsNothing);

      await goTo(tester, ConnectivityResult.none);
      expect(find.text('No internet'), findsOneWidget);
      await tester.tap(find.text('Offline mode'));
      await tester.pump();
      expect(settings.offlineMode, isTrue);
      expect(find.text('No internet'), findsNothing);

      await goTo(tester, ConnectivityResult.wifi);
      expect(find.text('You’re online again'), findsOneWidget);
      await tester.tap(find.text('Turn off Offline mode'));
      await tester.pump();
      expect(settings.offlineMode, isFalse);
      expect(find.byType(TextButton), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('either line can be closed, and stays closed', (tester) async {
    await show(tester, const Scaffold(bottomNavigationBar: MiniPlayer()));
    await goTo(tester, ConnectivityResult.none);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    expect(find.text('No internet'), findsNothing);
    // The next time the network goes is news again.
    await goTo(tester, ConnectivityResult.wifi);
    await goTo(tester, ConnectivityResult.none);
    await tester.tap(find.text('Offline mode'));
    await goTo(tester, ConnectivityResult.wifi);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    for (final to in [ConnectivityResult.none, ConnectivityResult.wifi]) {
      await goTo(tester, to);
      expect(find.byTooltip('Close'), findsNothing);
    }
    expect(settings.offlineMode, isTrue);
  });

  testWidgets('Offline mode you switched on yourself is left alone', (tester) async {
    await show(tester, const Scaffold(bottomNavigationBar: MiniPlayer()));
    settings.offlineMode = true;
    await goTo(tester, ConnectivityResult.none);
    expect(find.text('No internet'), findsNothing);
    await goTo(tester, ConnectivityResult.wifi);
    expect(find.text('You’re online again'), findsNothing);
  });

  testWidgets('an answer from before the network came back says nothing', (tester) async {
    final heard = StreamController<List<ConnectivityResult>>.broadcast();
    final asked = <Completer<List<ConnectivityResult>>>[];
    final status = NetworkStatus(changes: heard.stream, check: () => (asked..add(Completer())).last.future);
    // The first look, answered late.
    heard.add([ConnectivityResult.wifi]);
    await tester.pump();
    asked.single.complete([ConnectivityResult.none]);
    await tester.pump(const Duration(seconds: 4));
    expect(asked, hasLength(1));
    // Gone, asked about, and back before the answer.
    heard.add([ConnectivityResult.none]);
    await tester.pump(const Duration(seconds: 4));
    expect(asked, hasLength(2));
    heard.add([ConnectivityResult.wifi]);
    await tester.pump();
    asked.last.complete([ConnectivityResult.none]);
    await tester.pump(const Duration(seconds: 4));
    expect(status.offline, isFalse);
    // Really gone.
    heard.add([ConnectivityResult.none]);
    await tester.pump(const Duration(seconds: 4));
    asked.last.complete([ConnectivityResult.none]);
    await tester.pump();
    expect(status.offline, isTrue);
    status.dispose();
    await heard.close();
  });

  testWidgets('the big player shows a running sleep timer, and the paired device that plays', (tester) async {
    await show(tester, const NowPlayingPage());
    expect(find.byIcon(Icons.bedtime_rounded), findsNothing);
    player.setSleepTimer(const Duration(minutes: 5));
    await tester.pump();
    expect(find.byIcon(Icons.bedtime_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.bedtime_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('Turn off timer'));
    await tester.tap(find.text('Turn off timer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byIcon(Icons.bedtime_rounded), findsNothing);

    expect(find.text('Desk computer'), findsNothing);
    sync.tell(true);
    await tester.pump();
    expect(find.text('Desk computer'), findsOneWidget);
    sync.tell(false);
    await tester.pump();
    expect(find.text('Desk computer'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
