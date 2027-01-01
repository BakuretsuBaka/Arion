import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/play_queue.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/discord_presence.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/flac_first.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/playlist_import.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/songlink.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/direct_link.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/sources/zophar.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/ui/cover_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine extends PlatformPlayer {
  _Engine() : super(configuration: const PlayerConfiguration());
  var queued = <String>[];
  @override
  Future<void> stop() async {
    queued = [];
    playingController.add(false);
  }

  @override
  Future<void> pause() async => playingController.add(false);
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> seek(Duration d) async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    queued = [(playable as Media).uri];
    playingController.add(play);
  }

  @override
  Future<void> add(Media media) async => queued.add(media.uri);
  @override
  Future<void> remove(int index) async => queued.removeAt(index);
}

class _NeverReady implements DiscordConnection {
  var closes = 0;
  @override
  Future<void> get ready async => throw const SocketException('not now');
  @override
  void send(List<int> bytes) {}
  @override
  Future<void> get closed => Completer<void>().future;
  @override
  void close() => closes++;
}

Track song(String n, {String? id, String artist = 'A'}) => Track(
    id: id ?? 'saavn:$n', title: n, artist: artist, origin: TrackOrigin.saavn, uri: 'https://example.invalid/$n.mp3', duration: const Duration(minutes: 3));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('arion_deep_audit');
  });
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  (PlayerService, _Engine) playerFor(UserLibrary user) {
    final engine = _Engine();
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: engine));
    addTearDown(player.dispose);
    return (player, engine);
  }

  test('a link whose escapes can’t be read is no crash', () async {
    const odd = 'http://x.com/a/M%E4rz.mp3';
    expect(MusicLink.parse(odd), isNull);
    expect(MusicLink.parse('https://www.youtube.com/watch?v=%E4'), isNull);
    expect(PlaylistImport.isImportLink('https://open.spotify.com/playlist/%E4'), isFalse);
    expect(SongLink.page('https://open.spotify.com/track/%E4'), isNull);
    expect(SongLink.share('https://open.spotify.com/track/%E4'), 'https://open.spotify.com/track/%E4');
    expect(ZopharSource.albumPage('https://www.zophar.net/music/%E4'), isNull);
    expect(DirectLink.isAudio(odd), isTrue);
    final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(Stream.value(Uint8List(500)), 200, headers: {'content-type': 'audio/mpeg'}));
    expect((await DirectLink.load(odd, client: client)).track.title, 'März');
    expect((await DirectLink.load('https://x.com/100%25%20Love.mp3', client: client)).track.title, '100% Love');
  });

  test('a long YouTube Music playlist is read to its end, and as far as it got when a page fails', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic> row(String id, [String? entry]) => {
      'musicResponsiveListItemRenderer': {
        'playlistItemData': {'videoId': id, 'playlistSetVideoId': ?entry},
        'flexColumns': [
          for (final (text, watch) in [('Song $id', true), ('Band', false)])
            {
              'musicResponsiveListItemFlexColumnRenderer': {
                'text': {
                  'runs': [
                    {
                      'text': text,
                      if (watch) 'navigationEndpoint': {'watchEndpoint': {'videoId': id}},
                    },
                  ],
                },
              },
            },
        ],
      },
    };
    Map<String, dynamic> more(String token) => {
      'continuationItemRenderer': {
        'continuationEndpoint': {'continuationCommand': {'token': token}},
      },
    };
    var broken = false, overlap = false;
    server.listen((request) async {
      final asked = jsonDecode(await utf8.decodeStream(request)) as Map;
      final token = asked['continuation'];
      if (broken && token == 't2') request.response.statusCode = 500;
      request.response.write(jsonEncode(switch (token) {
        null => {'responseContext': {'visitorData': 'me'}, 'contents': [row('a'), row('b'), more('t1')]},
        // Asked for by someone else, it starts over.
        _ when asked['context']['client']['visitorData'] != 'me' => {'onResponseReceivedActions': [row('a'), row('b'), more('t1')]},
        't1' when overlap => {'onResponseReceivedActions': [row('a'), row('b'), more('t2')]},
        't2' when overlap => {'onResponseReceivedActions': [row('c', 'entry1'), row('c', 'entry2'), more('t3')]},
        't3' when overlap => {'onResponseReceivedActions': [row('c', 'entry2'), row('d')]},
        't1' => {'onResponseReceivedActions': [row('c'), more('t2')]},
        _ => {'onResponseReceivedActions': [row('c'), row('d'), more('t2')]}, // the same again: the end
      }));
      await request.response.close();
    });
    final source = YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}');
    expect([for (final t in await source.playlist('VLx')) t.title], ['Song a', 'Song b', 'Song c', 'Song d']);
    broken = true;
    expect([for (final t in await source.playlist('VLx')) t.title], ['Song a', 'Song b', 'Song c']);
    broken = false;
    overlap = true;
    expect([for (final t in await source.playlist('VLx')) t.title], ['Song a', 'Song b', 'Song c', 'Song c', 'Song d']);
  });

  test('a YouTube Music page of repeats doesn’t end a playlist, and a song in it twice stays', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic> row(String id, [String? entry]) => {
      'musicResponsiveListItemRenderer': {
        'playlistItemData': {'videoId': id, 'playlistSetVideoId': ?entry},
        'flexColumns': [
          for (final (text, watch) in [('Song $id', true), ('Band', false)])
            {
              'musicResponsiveListItemFlexColumnRenderer': {
                'text': {
                  'runs': [
                    {
                      'text': text,
                      if (watch) 'navigationEndpoint': {'watchEndpoint': {'videoId': id}},
                    },
                  ],
                },
              },
            },
        ],
      },
    };
    Map<String, dynamic> more(String token) => {
      'continuationItemRenderer': {
        'continuationEndpoint': {'continuationCommand': {'token': token}},
      },
    };
    var pages = <String?, List<Map<String, dynamic>>>{};
    var asked = 0, failures = 0;
    server.listen((request) async {
      final token = (jsonDecode(await utf8.decodeStream(request)) as Map)['continuation'] as String?;
      asked++;
      if (token != null && failures > 0) {
        failures--;
        request.response.statusCode = 500;
      }
      request.response.write(jsonEncode({'rows': pages[token] ?? [row('a'), more('$token+')]}));
      await request.response.close();
    });
    var incomplete = 0;
    final source = YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}')..onIncomplete = () => incomplete++;
    Future<String> read() async => [for (final t in await source.playlist('VLx')) t.id.substring(3)].join(' ');

    pages = {null: [row('a'), row('b'), more('1')], '1': [row('a'), row('b'), more('2')], '2': [row('c'), row('d')]};
    expect(await read(), 'a b c d');
    pages = {
      null: [row('a', 'e1'), row('b', 'e2'), more('1')],
      '1': [row('b', 'e2'), row('a', 'e3'), row('c', 'e4')],
    };
    expect(await read(), 'a b a c');
    // One failed page is asked for again.
    failures = 1;
    expect(await read(), 'a b a c');
    expect(incomplete, 0);
    failures = 2;
    expect(await read(), 'a b');
    expect(incomplete, 1);
    // One that never ends is given up.
    pages = {null: [row('a'), more('x')]};
    asked = 0;
    expect(await read(), 'a');
    expect(asked, 4);
  });

  test('“Undo changes” finds the original however the song was saved or read again', () async {
    var user = await UserLibrary.load(directory: dir);
    Track file(String id, {String title = 'Real'}) =>
        Track(id: id, title: title, artist: 'Band', album: 'Album', origin: TrackOrigin.link, uri: 'https://x.invalid/a.ogg', genres: const ['Rock']);
    void edit(String id) => user.editInApp(id, title: 'Mine', artist: 'Me', album: 'Own', genres: ['Jazz'], was: user.resolve(file(id)));
    (String, String, String, String) tags(Track t) => (t.rawTitle, t.rawArtist, t.album, t.genres.join());

    // Edited, and edited again, before it is saved the way it is shown.
    edit('link:1');
    edit('link:1');
    user.like(user.resolve(file('link:1')));
    // Its file or its details read again after the change.
    for (final id in ['link:2', 'link:3', 'link:4']) {
      user.like(file(id));
      edit(id);
    }
    user.applyFileTags(file('link:2', title: 'Retagged'));
    user.applyDetails(file('link:3').copyWith(album: 'Found', albumId: 'x'));
    user.applyDetails(user.resolve(file('link:4')).copyWith(year: 1999)); // nothing found but the year
    for (final id in ['link:1', 'link:2', 'link:3', 'link:4']) {
      expect(tags(user.resolve(user.stored(id)!)), ('Mine', 'Me', 'Own', 'Jazz'));
    }
    await user.flush();
    user.dispose();

    user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    for (final id in ['link:1', 'link:2', 'link:3', 'link:4']) {
      user.undoAppEdit(id);
    }
    expect(tags(user.resolve(user.stored('link:1')!)), ('Real', 'Band', 'Album', 'Rock'));
    expect(tags(user.resolve(user.stored('link:2')!)), ('Retagged', 'Band', 'Album', 'Rock'));
    expect(tags(user.resolve(user.stored('link:3')!)), ('Real', 'Band', 'Found', 'Rock'));
    expect(tags(user.resolve(user.stored('link:4')!)), ('Real', 'Band', 'Album', 'Rock'));
  });

  test('a file’s own tags are saved as written, whatever is shown', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final before = Track.featured;
    Track.featured = 'move';
    addTearDown(() => Track.featured = before);
    user.like(song('x'));
    user.applyFileTags(song('x').copyWith(title: 'Hit (feat. Guest)', artist: 'Star'));
    expect(user.stored('saavn:x')!.rawTitle, 'Hit (feat. Guest)');
    expect(user.stored('saavn:x')!.rawArtist, 'Star');
  });

  test('a song replaced by one already in the playlist is there once', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final pl = user.createPlaylist('p', tracks: [song('a'), song('b'), song('c')]);
    user.replaceTrack('saavn:a', song('c'));
    expect(pl.trackIds, ['saavn:b', 'saavn:c']);
    user.replaceTrack('saavn:b', song('d'));
    expect(pl.trackIds, ['saavn:d', 'saavn:c']);
  });

  test('a backup’s new songs in an offline playlist are downloaded', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final pl = user.createPlaylist('p', tracks: [song('a')]);
    user.addToPlaylist(pl, song('b'));
    final backup = jsonDecode(jsonEncode(await user.exportData())) as Map<String, dynamic>;
    user.removeFromPlaylist(pl, 'saavn:b');
    user.setOffline(pl, true);
    final wanted = <String>[];
    user.onWantOffline = (tracks) => wanted.addAll(tracks.map((t) => t.title));
    await user.importData(backup);
    expect(pl.trackIds, ['saavn:a', 'saavn:b']);
    expect(wanted, ['b']);
  });

  test('your changes to a file that can’t be written to show in the library, until undone', () async {
    final music = Directory(p.join(dir.path, 'music'))..createSync();
    final file = File(p.join(music.path, 'Old name.mp3'))..writeAsStringSync('x');
    final user = await UserLibrary.load(directory: Directory(p.join(dir.path, 'data'))..createSync());
    final library = LibraryService(user, artworkDirectory: Directory(p.join(dir.path, 'covers')));
    addTearDown(user.dispose);
    addTearDown(library.dispose);
    await library.scan([music.path]);
    final id = 'local:${file.path}';
    expect(library.byId(id)!.title, 'Old name');

    user.editInApp(id, title: 'Mine', artist: 'Me', album: 'Own', genres: ['Jazz']);
    expect(library.tracks.single.title, 'Mine');
    expect(library.tracks.single.genres, ['Jazz']);
    expect(library.byId(id)!.artist, 'Me');
    expect(library.resolveForDisplay(library.localTracks.single).album, 'Own');
    await user.setCover(id, Uint8List.fromList([1]));
    expect(library.byId(id)!.artPath, user.coverPath(id));

    // Liking the song as it is shown doesn't make the change the file's own.
    user.like(library.byId(id)!);
    expect(library.likedForView.single.title, 'Mine');
    expect(user.stored(id)!.rawTitle, 'Old name');
    user.undoAppEdit(id);
    expect(library.tracks.single.title, 'Old name');
    expect(library.likedForView.single.title, 'Old name');
  });

  test('an online song’s own details come back with “Undo changes”', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    user.like(song('Real'));
    user.editInApp('saavn:Real', title: 'Mine', artist: 'Me', album: 'Own', genres: []);
    final shown = user.resolve(song('Real'));
    expect(shown.title, 'Mine');
    user.createPlaylist('p', tracks: [shown]);
    expect(user.resolve(user.stored('saavn:Real')!).title, 'Mine');
    user.undoAppEdit('saavn:Real');
    expect(user.resolve(user.stored('saavn:Real')!).title, 'Real');
  });

  test('metadata refresh does not overwrite the base with app-only tags', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final original = song('base');
    user.like(original);
    user.editInApp(original.id, title: 'Edited', artist: 'Me', album: 'Own', genres: ['Jazz']);
    user.applyFileTags(original.copyWith(title: 'New title', artist: 'New artist'));
    user.applyDetails(original.copyWith(album: 'New album'));
    expect(user.resolve(user.stored(original.id)!).title, 'Edited');
    await user.flush();
    final reloaded = await UserLibrary.load(directory: dir);
    addTearDown(reloaded.dispose);
    reloaded.undoAppEdit(original.id);
    final raw = reloaded.stored(original.id)!;
    expect((raw.rawTitle, raw.rawArtist, raw.album), ('New title', 'New artist', 'New album'));
    expect(raw.genres, original.genres);
    await reloaded.flush();
  });

  test('persistent queue filters Jam entries and remaps indexes', () {
    final temporary = Track(id: 'jam:7', title: 'Theirs', origin: TrackOrigin.link, uri: 'http://example.invalid/jam/song?key=secret');
    final q = PlayQueue();
    q.replace([temporary, song('mine'), song('next')], [temporary, song('mine'), song('next')]);
    q.index = 1;
    q.addToQueue([temporary, song('extra')]);
    final saved = q.persistentJson()!;
    expect(saved['index'], 0);
    expect(saved['queued'], [1]);
    expect((saved['order'] as List).cast<Track>().map((t) => t.title), ['mine', 'extra', 'next']);
    expect(jsonEncode(saved), isNot(contains('secret')));
    expect(jsonEncode(temporary.toPortableJson()), isNot(contains('secret')));
    q.index = 0;
    expect(q.persistentJson(), isNull);
  });

  test('a Jam saved copy must still be the same file, not just the same path', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final file = File(p.join(dir.path, 'copy.mp3'))..writeAsStringSync('audio');
    final copy = Track(id: 'local:${file.path}', title: 'Copy', origin: TrackOrigin.local, path: file.path, uri: file.path);
    final temporary = Track(id: 'jam:7', title: 'Host', origin: TrackOrigin.link);
    user.noteHostCopy(temporary.id, copy);
    user.like(copy);
    expect(user.isLiked(temporary), isTrue);
    final edited = user.aboutToEdit(file.path);
    file.writeAsStringSync('audio with tags');
    edited();
    expect(user.hostCopy(temporary.id), copy);
    file.writeAsStringSync('different recording now');
    expect(user.hostCopy(temporary.id), isNull);
    expect(user.isLiked(temporary), isFalse);
    await user.flush();
  });

  test('mixed playlist saves wait for copies and preserve the requested order', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final a = Track(id: 'jam:a', title: 'A', origin: TrackOrigin.link);
    final c = Track(id: 'jam:c', title: 'C', origin: TrackOrigin.link);
    final first = Completer<Track?>(), last = Completer<Track?>();
    user.keepCopy = (t) => t.id == a.id ? first.future : last.future;
    final pl = user.createPlaylist('mix');
    final adding = user.addSongsToPlaylist(pl, [a, song('b'), c]);
    final later = user.addSongsToPlaylist(pl, [song('later')]);
    last.complete(song('c'));
    await pumpEventQueue();
    expect(pl.trackIds, ['saavn:b', 'saavn:c', 'saavn:later']);
    first.complete(song('a'));
    expect(await adding, 3);
    expect(await later, 1);
    expect(pl.trackIds, ['saavn:a', 'saavn:b', 'saavn:c', 'saavn:later']);
    await user.flush();
  });

  test('a playlist reordered during two Jam transfers keeps the latest order', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final h = Track(id: 'jam:h', title: 'H', origin: TrackOrigin.link);
    final j = Track(id: 'jam:j', title: 'J', origin: TrackOrigin.link);
    final first = Completer<Track?>(), last = Completer<Track?>();
    user.keepCopy = (t) => t.id == h.id ? first.future : last.future;
    final pl = user.createPlaylist('mix', tracks: [song('a'), song('b'), song('c')]);
    final adding = user.addSongsToPlaylist(pl, [h, j]);
    user.movePlaylistTrack(pl, 2, 0);
    expect(pl.trackIds, ['saavn:c', 'saavn:a', 'saavn:b']);

    last.complete(song('j'));
    await pumpEventQueue();
    expect(pl.trackIds, ['saavn:c', 'saavn:a', 'saavn:b', 'saavn:j']);
    first.complete(song('h'));
    expect(await adding, 2);
    expect(pl.trackIds, ['saavn:c', 'saavn:a', 'saavn:b', 'saavn:h', 'saavn:j']);
    await user.flush();
  });

  test('a song streamed from a Jam’s host is not kept: its address holds the key', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final (player, _) = playerFor(user);
    player.sessionFile = File(p.join(dir.path, 'session.json'));
    await player.playQueue([song('mine')]);
    await player.flushSession();
    final transient = Track(id: 'jam:7', title: 'Theirs', origin: TrackOrigin.link, uri: 'http://192.168.0.2:1/jam/song?key=secret');
    player.addToQueue(transient);
    await player.flushSession();
    expect(player.sessionFile!.readAsStringSync(), isNot(contains('secret')));
    await player.playQueue([transient], alone: true);
    await player.flushSession();
    await user.flush();
    expect([for (final r in user.recent) r.track?.title], ['mine']);
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      expect(f.readAsStringSync(), isNot(contains('secret')), reason: f.path);
    }
  });

  test('a queue with a Jam host’s song further on is saved without it, at the right song', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final file = File(p.join(dir.path, 'session.json'));
    final (player, _) = playerFor(user);
    player.sessionFile = file;
    final theirs = Track(id: 'jam:7', title: 'Theirs', origin: TrackOrigin.link, uri: 'http://192.168.0.2:1/jam/song?key=secret');
    await player.playQueue([theirs, song('a'), song('b')], start: 2);
    await player.flushSession();
    // Again, for the position alone.
    await player.flushSession();
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      expect(f.readAsStringSync(), isNot(contains('secret')), reason: f.path);
    }
    final (next, _) = playerFor(user);
    next.sessionFile = file;
    await next.restoreSession();
    expect([for (final t in next.queue) t.title], ['a', 'b']);
    expect(next.current?.title, 'b');
  });

  test('the recap’s song on repeat is not queued behind itself', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final (player, engine) = playerFor(user);
    player
      ..gapless = true
      ..cycleRepeat();
    await player.preview(song('recap'));
    await pumpEventQueue();
    expect(player.previewing, isTrue);
    expect(engine.queued.length, 1);
  });

  test('unmuting goes back to how loud it was', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final (player, _) = playerFor(user);
    await player.setVolume(35);
    await player.toggleMute();
    expect(player.volume, 0);
    await player.toggleMute();
    expect(player.volume, 35);
    await player.setVolume(0); // with the slider
    await player.toggleMute();
    expect(player.volume, 100);
  });

  test('shuffle turned off on a queued song goes on where the album was', () {
    final songs = [for (final n in ['a', 'b', 'c', 'd']) song(n)];
    final q = PlayQueue()
      ..replace([...songs], songs)
      ..index = 1;
    q.addToQueue([song('x')]);
    q.goTo(2);
    q.reorder(shuffle: false);
    expect([for (final t in q.order) t.title], ['a', 'b', 'x', 'c', 'd']);
    expect(q.current!.title, 'x');
  });

  test('a web page in place of the HiFi file: the song’s own source is used', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final audio = [0xff, 0xfb, 0x90, 0x00, ...List.filled(9000, 0)];
    server.listen((request) async {
      final flac = request.uri.path.endsWith('.flac');
      request.response.headers.contentType = ContentType('audio', 'mpeg');
      request.response.add(flac ? utf8.encode('<!DOCTYPE html><html>${' ' * 9000}</html>') : audio);
      await request.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    final own = Track(id: 'link:1', title: 'Song', artist: 'Band', duration: const Duration(seconds: 200), origin: TrackOrigin.link, uri: '$base/own.mp3', downloadExtension: 'mp3');
    final other = Track(id: 'hifi:7', title: 'Song', artist: 'Band', duration: const Duration(seconds: 200), origin: TrackOrigin.hifi, uri: 'hifi:7');
    final downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))
      ..flac = FlacFirst(
        sources: () => [(origin: TrackOrigin.hifi, search: (_) async => [OnlineResult(title: 'Song', subtitle: 'Band', kind: ResultKind.track, track: other)],
        stream: (_) async => ResolvedStream.withExtension('$base/a.flac', 'flac', lossless: true),
        )]);
    addTearDown(downloads.dispose);
    await downloads.download(own, dir.path);
    for (var i = 0; i < 100 && downloads.jobFor(own)?.done != true && downloads.jobFor(own)?.error == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(downloads.jobFor(own)!.error, isNull);
    expect(downloads.jobFor(own)!.done, isTrue);
    expect(dir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.mp3')), hasLength(1));
  });

  test('a failed yt-dlp update leaves the working one', () async {
    final now = Directory(p.join(dir.path, 'ytdlp'))..createSync();
    File(p.join(now.path, 'v')).writeAsStringSync('old');
    await expectLater(YtDlp.replaceFolder(now, Directory(p.join(dir.path, 'missing'))), throwsA(isA<FileSystemException>()));
    // A prior interrupted update may have left only the old installation.
    await now.rename('${now.path}.old');
    await expectLater(YtDlp.replaceFolder(now, Directory(p.join(dir.path, 'missing'))), throwsA(isA<FileSystemException>()));

    expect(File(p.join(now.path, 'v')).readAsStringSync(), 'old');
    final fresh = Directory(p.join(dir.path, 'fresh'))..createSync();
    File(p.join(fresh.path, 'v')).writeAsStringSync('new');
    await YtDlp.replaceFolder(now, fresh);
    expect(File(p.join(now.path, 'v')).readAsStringSync(), 'new');
    expect([for (final e in dir.listSync()) p.basename(e.path)], ['ytdlp']);
  });

  test('a connection Discord never answered on is closed', () async {
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    final (player, _) = playerFor(user);
    final settings = SettingsService(await SharedPreferences.getInstance())..discordPresence = true;
    final connection = _NeverReady();
    final presence = DiscordPresence(player, settings, connect: (_) async => connection);
    addTearDown(presence.dispose);
    await player.playQueue([song('a')]);
    for (var i = 0; i < 60 && connection.closes == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(connection.closes, 1);
  });

  test('imported files: artists as objects, and a quote inside a name', () {
    final json = PlaylistImport.fromFile('{"tracks":[{"name":"Song","artists":[{"name":"A"},{"name":"B"}]}]}');
    expect(json.songs.single.artist, 'A, B');
    final csv = PlaylistImport.fromFile('Track Name,Artist Name(s)\nBlue Monday 12" Mix,New Order\nNext,Band\n');
    expect(csv.songs.map((s) => '$s'), ['New Order - Blue Monday 12" Mix', 'Band - Next']);
  });

  test('an episode’s time counts its time zone', () {
    String item(String date) => '<item><title>$date</title><pubDate>$date</pubDate><enclosure url="https://e.com/${date.hashCode}.mp3" type="audio/mpeg"/></item>';
    final feed = PodcastSource.parseFeed(
        '<rss><channel><title>S</title>${item('Tue, 03 Jun 2025 08:00:00 -0700')}${item('Tue, 03 Jun 2025 10:00:00 +0200')}${item('Tue, 03 Jun 2025 09:00:00 GMT')}</channel></rss>', 'https://e.com/f')!;
    expect([for (final e in feed.episodes) e.published], [DateTime.utc(2025, 6, 3, 15), DateTime.utc(2025, 6, 3, 9), DateTime.utc(2025, 6, 3, 8)]);
  });

  test('lyrics are looked for by the whole title when only part of a word matches', () {
    expect(LyricsService.cleanTitle('Song (Without You)'), 'Song (Without You)');
    expect(LyricsService.cleanTitle('Stayin (Alive)'), 'Stayin (Alive)');
    expect(LyricsService.cleanTitle('Song (Live at Wembley)'), 'Song');
    expect(LyricsService.cleanTitle('Song (Remastered 2011)'), 'Song');
    expect(LyricsService.cleanTitle('Song (ft Someone)'), 'Song');
    expect(LyricsService.cleanTitle('Song (Featuring Someone)'), 'Song');
    expect(LyricsService.cleanTitle('Song (Edited)'), 'Song');
    expect(LyricsService.cleanTitle('Song - Radio Edit'), 'Song');
    expect(LyricsService.cleanTitle('Song - Club Remix'), 'Song');
  });

  testWidgets('a cover being applied can’t be left halfway, nor close the page behind', (tester) async {
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final library = LibraryService(user);
    final found = img.encodePng(img.Image(width: 60, height: 30));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(context: context, builder: (_) => CoverDialog(tracks: [song('a')], find: (_) async => found)),
              child: const Text('the page behind'),
            ),
          ),
        ),
      ),
    ));
    Future<void> settle() async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 25));
      }
    }

    await tester.tap(find.text('the page behind'));
    await settle();
    await tester.tap(find.text('Search for a cover'));
    await settle();
    await tester.tap(find.text('Apply'));
    await tester.pump();
    await tester.tapAt(const Offset(5, 5)); // outside
    await tester.pump();
    expect(find.byType(CoverDialog), findsOneWidget);
    await settle();
    expect(find.byType(CoverDialog), findsNothing);
    expect(find.text('the page behind'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await settle();
    library.dispose();
  });
}
