import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/services/songlink.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/discord_presence.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/song_details.dart';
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

/// Finds a cover only when asked, as another source would.
class _Details extends SongDetails {
  String? found;
  var asked = 0;
  @override
  String? knownCover(Track t) => found;
  @override
  bool showsArtistPhoto(Track t) => false;
  @override
  Future<String?> listCover(Track t) async {
    asked++;
    found = 'https://img.invalid/real-cover.jpg';
    return found;
  }
}

class _Fake implements DiscordConnection {
  final frames = <(int, Map<String, dynamic>)>[];
  final done = Completer<void>();
  @override
  Future<void> get ready async {}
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
  test('a remix’s button is an Arion link with the original’s page, whatever the setting', () {
    const page = 'https://www.youtube.com/watch?v=abcdefghijk';
    final source = Track(id: 'youtube:abcdefghijk', title: 'Lanterns', artist: 'Paper Ferries', origin: TrackOrigin.youtube, pageUrl: page);
    final remix = Track(id: 'remix:1', origin: TrackOrigin.remix, title: 'Lanterns (slowed)', artist: 'Paper Ferries', remix: Remix(source, const RemixFx(speed: 0.75)));
    for (final arion in [false, true]) {
      final a = DiscordPresence.activityFor(remix, playing: true, position: Duration.zero, duration: Duration.zero, now: DateTime(2026), arionLink: arion)!;
      final url = (a['buttons'] as List).first['url'] as String;
      expect(url, contains('x=s0.75'));
      expect(url, contains('u=${Uri.encodeQueryComponent(page)}'));
    }
  });

  test('your own file’s button links the song met online for it', () {
    final track = Track(id: 'local:1', title: 'Song', artist: 'Band', origin: TrackOrigin.local, uri: '/music/song.mp3');
    Object? first(String? link) => (DiscordPresence.activityFor(track, playing: true, position: Duration.zero, duration: Duration.zero, now: DateTime(2026), ownLink: link)!['buttons'] as List).first;
    expect(first('https://example.com/song'), {'label': 'Listen to this song', 'url': 'https://example.com/song'});
    expect((first(null) as Map)['label'], 'Get Arion');
  });

  test('a Zophar song’s button links the song, not its whole game', () {
    final track = Track(
      id: 'zophar:/soundfiles/nintendo-snes-spc/hover-racer/01%20Trackside.mp3',
      title: 'Trackside',
      artist: 'Band',
      origin: TrackOrigin.zophar,
      pageUrl: 'https://www.zophar.net/music/nintendo-snes-spc/hover-racer',
    );
    final activity = DiscordPresence.activityFor(track, playing: true, position: Duration.zero, duration: Duration.zero, now: DateTime(2026))!;
    expect((activity['buttons'] as List).first, {
      'label': 'Listen to this song',
      'url': 'https://fi.zophar.net/soundfiles/nintendo-snes-spc/hover-racer/01%20Trackside.mp3',
    });
  });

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

  test('a button to the song for online ones, and one to get Arion', () {
    List<String> buttons(Track track) => [
      for (final b in DiscordPresence.activityFor(track, playing: true, position: Duration.zero, duration: Duration.zero, now: now)!['buttons']! as List)
        '${(b as Map)['label']}|${b['url']}',
    ];
    const getArion = 'Get Arion|https://bakuretsubaka.github.io/Arion/';
    Track from(TrackOrigin origin, String? page) => Track(id: 'b', title: 'Song', artist: 'Band', origin: origin, uri: 'x', pageUrl: page);
    expect(buttons(from(TrackOrigin.youtube, 'https://music.youtube.com/watch?v=abc')),
        ['Listen to this song|https://music.youtube.com/watch?v=abc', getArion]);
    expect(buttons(from(TrackOrigin.local, 'https://example.com/x')), [getArion]);
    expect(buttons(from(TrackOrigin.link, 'http://files.example.com/a.mp3')), ['Listen to this song|http://files.example.com/a.mp3', getArion]);
    for (final own in ['http://localhost/a.mp3', 'http://192.168.1.5/a.mp3', 'http://nas.local/a.mp3', 'ftp://example.com/a.mp3']) {
      expect(buttons(from(TrackOrigin.link, own)), [getArion], reason: own);
    }
    expect(buttons(from(TrackOrigin.saavn, null)), [getArion]);
    // Mail.ru gives no page address; the file's id is enough for one.
    final mail = Track(id: 'mailru:ca6cd71a', title: 'Song', artist: 'Band', origin: TrackOrigin.mailru, uri: 'https://moosic.my.mail.ru/file/ca6cd71a.mp3');
    expect(buttons(mail), ['Listen to this song|https://my.mail.ru/music/songs/ca6cd71a', getArion]);
    expect(buttons(from(TrackOrigin.link, 'https://files.example.com/a.mp3?token=secret')), [getArion]);
    expect(buttons(from(TrackOrigin.link, 'https://user:pass@example.com/a.mp3')), [getArion]);
    expect(buttons(from(TrackOrigin.youtube, 'https://example.com/${'a' * 600}')), [getArion]);
    // Switched off, the status is as it was before there were buttons.
    final plain = DiscordPresence.activityFor(song(), playing: true, position: Duration.zero, duration: Duration.zero, now: now, buttons: false)!;
    expect(plain.containsKey('buttons'), isFalse);
  });

  test('with Arion links on, the listen button gives the code’s link', () {
    String? url(Track track, {String? own}) => ((DiscordPresence.activityFor(track,
            playing: true, position: Duration.zero, duration: Duration.zero, now: DateTime(2026), ownLink: own, arionLink: true)!['buttons'] as List)
        .first as Map)['url'] as String?;
    final online = Track(id: 'yt:a', title: 'T', artist: 'A', origin: TrackOrigin.youtube, pageUrl: 'https://music.youtube.com/watch?v=a');
    expect(SongCode.decode(url(online)!)!.link, 'https://music.youtube.com/watch?v=a');
    // An address that may hold a key stays out of the code as well.
    final keyed = Track(id: 'link:x', title: 'T', artist: 'A', origin: TrackOrigin.link, pageUrl: 'https://example.com/a.mp3?key=secret');
    expect(SongCode.decode(url(keyed)!)!.link, isNull);
  });

  test('with song.link links on, the listen button gives that page', () {
    SongLink.shareAsSongLink = true;
    addTearDown(() => SongLink.shareAsSongLink = false);
    String? url(Track track) => ((DiscordPresence.activityFor(track,
            playing: true, position: Duration.zero, duration: Duration.zero, now: DateTime(2026))!['buttons'] as List)
        .first as Map)['url'] as String?;
    expect(url(Track(id: 'yt:a', title: 'T', artist: 'A', origin: TrackOrigin.youtube, pageUrl: 'https://music.youtube.com/watch?v=a')),
        'https://song.link/https://music.youtube.com/watch?v=a');
    // A site song.link doesn't know keeps its own page.
    expect(url(Track(id: 'link:b', title: 'T', artist: 'A', origin: TrackOrigin.link, pageUrl: 'https://example.com/b')), 'https://example.com/b');
  });

  test('Arion links and song.link links are one or the other', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance())..shareSongLinks = true;
    settings.shareArionLinks = true;
    expect((settings.shareArionLinks, settings.shareSongLinks), (true, false));
    settings.shareSongLinks = true;
    expect((settings.shareArionLinks, settings.shareSongLinks), (false, true));
    settings.importPortable({'shareArionLinks': true, 'shareSongLinks': true});
    expect((settings.shareArionLinks, settings.shareSongLinks), (true, false));
  });

  test('messages and where Discord listens', () {
    final bytes = DiscordPresence.frame(1, {'a': 1});
    final data = ByteData.sublistView(bytes);
    expect([data.getInt32(0, Endian.little), data.getInt32(4, Endian.little)], [1, 7]);
    expect(utf8.decode(bytes.sublist(8)), '{"a":1}');
    expect(DiscordPresence.socketPaths({'TMPDIR': '/var/T/'}, windows: false).first, '/var/T/discord-ipc-0');
    expect(DiscordPresence.socketPaths(const {}, windows: true).first, r'\\.\pipe\discord-ipc-0');
  });

  test('it shows what plays, nothing when turned off, and clears when it stops', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_discord');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final fake = _Fake();
    var connects = 0;
    final presence = DiscordPresence(player, settings, clientId: '123', minGap: Duration.zero, connect: (id) async {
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

    expect(settings.discordPresence, isTrue, reason: 'on by default');
    expect(settings.discordButtons, isTrue);
    settings.discordPresence = false;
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

  test('it waits for Discord to say it is ready before sending anything', () async {
    final dir = await Directory.systemTemp.createTemp('arion_ipc');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/discord-ipc-0';
    final server = await ServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
    addTearDown(server.close);
    final seen = <int>[];
    final reachedReady = Completer<void>();
    server.listen((client) {
      client.listen((bytes) {
        seen.add(ByteData.sublistView(Uint8List.fromList(bytes)).getInt32(0, Endian.little));
        if (seen.length == 1) {
          // Late on purpose: nothing may be sent meanwhile.
          Timer(const Duration(milliseconds: 200), () {
            client.add(DiscordPresence.frame(1, {'cmd': 'DISPATCH', 'evt': 'READY', 'data': {}}));
            reachedReady.complete();
          });
        }
      });
    });
    final connection = await DiscordPresence.connectSocket(path);
    connection.send(DiscordPresence.frame(0, {'v': 1, 'client_id': '1'}));
    var ready = false;
    unawaited(connection.ready.then((_) => ready = true));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ready, isFalse);
    await connection.ready.timeout(const Duration(seconds: 3));
    expect(ready, isTrue);
    connection.close();
  });

  test('Discord started after the song is told of it', () async {
    SharedPreferences.setMockInitialValues({'discordPresence': true});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_discord_late');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final fake = _Fake();
    var running = false, now = DateTime(2027);
    final presence = DiscordPresence(player, settings,
        clientId: '1', minGap: Duration.zero, clock: () => now, retryEvery: const Duration(milliseconds: 200), connect: (_) async => running ? fake : null);
    addTearDown(() async {
      presence.dispose();
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    await player.playOne(song());
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(fake.frames, isEmpty);
    running = true;
    now = now.add(const Duration(seconds: 30));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(fake.frames.where((f) => f.$2['args']?['activity'] != null), isNotEmpty);
  });

  test('every new song is shown, even while the player keeps reporting', () async {
    SharedPreferences.setMockInitialValues({'discordPresence': true});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_discord2');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final fake = _Fake();
    final presence = DiscordPresence(player, settings, clientId: '1', minGap: const Duration(milliseconds: 300), connect: (_) async => fake);
    addTearDown(() async {
      presence.dispose();
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    Track named(String n, {String? art}) => Track(id: 'saavn:$n', title: 'Song $n', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n', artUrl: art);
    List<String> shownTitles() => [
      for (final f in fake.frames)
        if (f.$2['args']?['activity'] case final Map a) '${a['details']}|${(a['assets'] as Map)['large_image']}',
    ];

    await player.playOne(named('One'));
    // The player keeps reporting (position, buffering) while a song plays.
    for (var i = 0; i < 12; i++) {
      player.position = Duration(milliseconds: i * 100);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(shownTitles(), ['Song One|arion']);
    await player.playOne(named('Two', art: 'https://img.invalid/two.jpg'));
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(shownTitles().last, 'Song Two|https://img.invalid/two.jpg');
  });

  test('a song without a cover of its own shows the one found from another source', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_discord_cover');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final fake = _Fake();
    final details = _Details();
    final presence = DiscordPresence(player, settings, clientId: '1', minGap: Duration.zero, details: details, connect: (_) async => fake);
    addTearDown(() async {
      presence.dispose();
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    // Mail.ru sends the artist's profile picture when it has no cover.
    await player.playOne(song(origin: TrackOrigin.mailru, art: 'https://img.invalid/_avatarbig'));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(details.asked, 1);
    final images = [
      for (final f in fake.frames)
        if (f.$2['args']?['activity'] != null) f.$2['args']['activity']['assets']['large_image'],
    ];
    expect(images.last, 'https://img.invalid/real-cover.jpg');
  });

  test('a local song whose cover is only in its file shows a found cover, when covers may be looked up', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_discord_local_cover');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final fake = _Fake();
    final details = _Details();
    final presence = DiscordPresence(player, settings, clientId: '1', minGap: Duration.zero, details: details, connect: (_) async => fake);
    addTearDown(() async {
      SongDetails.lookupAnyCover = false;
      presence.dispose();
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    List<Object?> images() => [
      for (final f in fake.frames)
        if (f.$2['args']?['activity'] != null) f.$2['args']['activity']['assets']['large_image'],
    ];
    final local = song(origin: TrackOrigin.local).copyWith(artBytes: Uint8List.fromList([1, 2, 3]));
    // Off: nothing is sent out, so Discord gets the Arion picture.
    SongDetails.lookupAnyCover = false;
    await player.playOne(local);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(details.asked, 0);
    expect(images().last, 'arion');
    // On: the cover found for it.
    SongDetails.lookupAnyCover = true;
    await player.playOne(local.copyWith(id: 'local:2'));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(details.asked, 1);
    expect(images().last, 'https://img.invalid/real-cover.jpg');
    // Matched with an online song: its picture, with nothing looked up.
    SongDetails.lookupAnyCover = false;
    user.noteOwnCopy('local:3', song().copyWith(artUrl: 'https://img.invalid/matched.jpg'));
    await player.playOne(local.copyWith(id: 'local:3'));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(details.asked, 1);
    expect(images().last, 'https://img.invalid/matched.jpg');
    // A link from an upload you made is offered while the feature is on.
    String? button() => (fake.frames.last.$2['args']['activity']['buttons'] as List).first['url'] as String?;
    user.noteUpload('local:3', 'https://litter.catbox.moe/x.mp3', expires: DateTime.now().add(const Duration(hours: 1)), size: 3);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(button(), isNot('https://litter.catbox.moe/x.mp3'));
    settings.localLinkHours = 1;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(button(), 'https://litter.catbox.moe/x.mp3');
  });
}
