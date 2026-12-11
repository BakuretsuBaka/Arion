import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/discord_presence.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:shared_preferences/shared_preferences.dart';

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
}

class _Fake implements DiscordConnection {
  final frames = <(int, Map<String, dynamic>)>[];
  final done = Completer<void>();
  @override
  void send(List<int> bytes) {
    final data = ByteData.sublistView(Uint8List.fromList(bytes));
    frames.add((data.getInt32(0, Endian.little), jsonDecode(utf8.decode(bytes.sublist(8))) as Map<String, dynamic>));
  }

  @override
  Future<void> get closed => done.future;
  @override
  void close() {
    if (!done.isCompleted) done.complete();
  }
}

Track song({String? art, String album = 'Visions', TrackOrigin origin = TrackOrigin.saavn}) => Track(
  id: '${origin.name}:1', title: 'Genesis', artist: 'Grimes', album: album, origin: origin, uri: 'https://x.invalid/1', artUrl: art,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 11, 20);

  test('what is shown for a song', () {
    final a = DiscordPresence.activityFor(song(art: 'https://img.invalid/a.jpg'), playing: true, position: const Duration(seconds: 30), duration: const Duration(minutes: 3), now: now)!;
    expect(a['type'], 2);
    expect([a['details'], a['state']], ['Genesis', 'Grimes']);
    expect((a['assets'] as Map)['large_image'], 'https://img.invalid/a.jpg');
    final t = a['timestamps'] as Map;
    expect(t['start'], now.subtract(const Duration(seconds: 30)).millisecondsSinceEpoch);
    expect(t['end'] - t['start'], 180000);
    // No picture on the web: Arion's own; paused, a station or a podcast: nothing.
    expect(((DiscordPresence.activityFor(song(), playing: true, position: Duration.zero, duration: Duration.zero, now: now)!['assets']) as Map)['large_image'], 'arion');
    for (final track in [song(origin: TrackOrigin.radio), song(origin: TrackOrigin.podcast), null]) {
      expect(DiscordPresence.activityFor(track, playing: true, position: Duration.zero, duration: Duration.zero, now: now), isNull);
    }
    expect(DiscordPresence.activityFor(song(), playing: false, position: Duration.zero, duration: Duration.zero, now: now), isNull);
  });

  test('messages and where Discord listens', () {
    final bytes = DiscordPresence.frame(1, {'a': 1});
    final data = ByteData.sublistView(bytes);
    expect([data.getInt32(0, Endian.little), data.getInt32(4, Endian.little)], [1, 7]);
    expect(utf8.decode(bytes.sublist(8)), '{"a":1}');
    expect(DiscordPresence.socketPaths({'TMPDIR': '/var/T/'}, windows: false).first, '/var/T/discord-ipc-0');
    expect(DiscordPresence.socketPaths(const {}, windows: true).first, r'\\.\pipe\discord-ipc-0');
  });

  test('it shows what plays, only when turned on, and clears when it stops', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_discord');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final fake = _Fake();
    var connects = 0;
    final presence = DiscordPresence(player, settings, clientId: '123', connect: (id) async {
      connects++;
      return fake;
    });
    addTearDown(() async {
      presence.dispose();
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 700));

    expect(settings.discordPresence, isFalse, reason: 'off by default');
    await player.playOne(song());
    await settle();
    expect(connects, 0);
    expect(fake.frames, isEmpty);

    settings.discordPresence = true;
    await settle();
    expect(connects, 1);
    expect(fake.frames.first.$1, 0);
    expect(fake.frames.first.$2, {'v': 1, 'client_id': '123'});
    final shown = fake.frames.last.$2;
    expect(shown['cmd'], 'SET_ACTIVITY');
    expect(shown['args']['activity']['details'], 'Genesis');

    await player.pause();
    await settle();
    expect(fake.frames.last.$2['args'].containsKey('activity'), isFalse);

    settings.discordPresence = false;
    await settle();
    expect(fake.done.isCompleted, isTrue);
  });
}
