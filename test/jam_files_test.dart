import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/jam_files.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Player extends ChangeNotifier implements JamPlayer {
  final songs = <Track>[];
  @override
  int index = 0;
  @override
  bool playing = false;
  @override
  Track? get current => songs.isEmpty ? null : songs[index];
  @override
  int get queueLength => songs.length;
  @override
  List<Track> get queue => songs;
  @override
  List<Track> get upNext => songs.length > index + 1 ? songs.sublist(index + 1) : const [];
  @override
  Future<void> playQueue(List<Track> tracks, {bool alone = false}) async {
    songs
      ..clear()
      ..addAll(tracks);
    notifyListeners();
  }

  @override
  void addToQueue(Track t, {bool next = false}) {
    songs.add(t);
    notifyListeners();
  }

  @override
  void removeAt(int i) => songs.removeAt(i);
  @override
  void move(int from, int to) => songs.insert(to, songs.removeAt(from));
  @override
  Future<void> next({bool picked = true}) async => index++;
  @override
  Duration position = Duration.zero;
  @override
  Future<void> seek(Duration to) async => position = to;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> play() async => playing = true;
}

class _Device {
  late final Directory root;
  late final UserLibrary user;
  late final LibraryService library;
  late final JamFiles files;
  late final JamService jam;
  final player = _Player();

  static Future<_Device> open(String name) async {
    final d = _Device();
    d.root = Directory.systemTemp.createTempSync('arion_jam_$name');
    final music = Directory(p.join(d.root.path, 'Music'))..createSync();
    d.user = await UserLibrary.load(directory: d.root);
    d.library = LibraryService(d.user);
    d.files = JamFiles(
      user: d.user,
      library: d.library,
      temporary: Directory(p.join(d.root.path, 'jam')),
      keepIn: () => p.join(music.path, 'Jam'),
      folders: () => [music.path],
      onKept: (id, next) {
        for (var i = 0; i < d.player.songs.length; i++) {
          if (d.player.songs[i].id == id) d.player.songs[i] = next;
        }
      },
    );
    d.jam = JamService(d.player, const [], files: d.files, findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    File(p.join(music.path, '$name song.mp3')).writeAsStringSync('audio of $name');
    await d.library.scan([music.path]);
    return d;
  }

  List<File> get waiting => Directory(p.join(root.path, 'jam')).existsSync()
      ? Directory(p.join(root.path, 'jam')).listSync(recursive: true).whereType<File>().toList()
      : [];
}

Future<void> _until(bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

class _Source implements OnlineSource {
  _Source(this.id);
  @override
  final String id;
  int asked = 0;
  @override
  Future<List<OnlineResult>> search(String query) async {
    asked++;
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('names from the other side are made harmless', () {
    expect(JamFiles.safeName('../../etc/passwd.mp3'), 'passwd.mp3');
    expect(JamFiles.safeName(r'..\..\evil.exe'), isNull);
    expect(JamFiles.safeName('.hidden.m4a'), 'hidden.m4a');
  });

  test('concurrent copies with the same filename never overwrite each other', () async {
    final d = await _Device.open('collision');
    final a = StreamController<List<int>>(), b = StreamController<List<int>>();
    final one = d.files.save(a.stream, 'same.mp3');
    final two = d.files.save(b.stream, 'same.mp3');
    a.add([1, 2, 3]);
    b.add([4, 5, 6]);
    await a.close();
    final first = (await one)!;
    await b.close();
    final second = (await two)!;
    expect(first.path, isNot(second.path));
    expect(File(first.path!).readAsBytesSync(), [1, 2, 3]);
    expect(File(second.path!).readAsBytesSync(), [4, 5, 6]);
    await d.user.flush();
  });

  test('files go both ways and stay only when liked', () async {
    final host = await _Device.open('host'), guest = await _Device.open('guest');
    expect(await host.jam.startHosting(), isNull);
    expect(await guest.jam.join(host.jam.code!, 'G'), isNull);
    expect(guest.jam.canShareFiles, isTrue);
    final mine = guest.library.tracks.single, theirs = host.library.tracks.single;

    // The guest's file plays on the host, from a temporary copy.
    expect(await guest.jam.sendSong(mine), isTrue);
    await _until(() => host.player.songs.length == 1);
    expect(host.waiting, hasLength(1));
    expect(host.user.likedIds, isEmpty);

    // The host's own file turns up in the guest's search, without its path.
    final found = (await guest.jam.searchSongs('host')).single;
    expect(found.file, isTrue);
    expect(found.id, isNot(contains(host.root.path)));
    // Not queued yet: it can't be taken.
    expect(await guest.jam.saveSong(found), isFalse);
    guest.jam.addSong(found);
    await _until(() => host.player.songs.length == 2);
    expect(host.player.songs.last.id, theirs.id);
    expect(await guest.jam.saveSong(found), isTrue);
    expect(guest.user.likedIds.single, endsWith(p.join('Jam', 'host song.mp3')));

    await host.jam.stop();
    await _until(() => !guest.jam.active);
    // The song that is playing waits for the next start; nothing is kept.
    host.player.songs.clear();
    await host.files.clear();
    expect(host.waiting, isEmpty);

    // Liked by the host: kept.
    expect(await host.jam.startHosting(), isNull);
    expect(await guest.jam.join(host.jam.code!, 'G'), isNull);
    expect(await guest.jam.sendSong(mine), isTrue);
    await _until(() => host.player.songs.length == 1);
    host.user.like(host.player.songs.single);
    await _until(() => host.user.likedIds.single.endsWith(p.join('Jam', 'guest song.mp3')));
    await _until(() => host.waiting.isEmpty);
    expect(host.player.songs.single.id, host.user.likedIds.single);
    await host.jam.stop();
    expect(File(host.user.likedIds.single.substring(6)).existsSync(), isTrue);
    await guest.jam.stop();

    // Liked and the Jam ended at once: the copy still finishes first.
    host.player.songs.clear();
    expect(await host.jam.startHosting(), isNull);
    expect(await guest.jam.join(host.jam.code!, 'G'), isNull);
    expect(await guest.jam.sendSong(mine), isTrue);
    await _until(() => host.player.songs.length == 1);
    host.user.like(host.player.songs.single);
    host.player.songs.clear();
    await host.files.clear();
    final liked = host.user.likedIds.where((id) => id.contains('Jam')).toList();
    expect(liked, hasLength(2));
    for (final id in liked) {
      expect(File(id.substring(6)).existsSync(), isTrue, reason: id);
    }
    await guest.jam.stop();
    await host.user.flush();
    await guest.user.flush();
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('liking the host’s own file in the player, or adding it to a playlist, saves a copy of it', () async {
    final host = await _Device.open('host'), guest = await _Device.open('guest');
    var failed = 0;
    guest.user
      ..keepCopy = guest.jam.keepCopy
      ..onCopyFailed = (_) => failed++;
    host.player
      ..songs.add(host.library.tracks.single)
      ..playing = true;
    expect(await host.jam.startHosting(), isNull);
    expect(await guest.jam.join(host.jam.code!, 'G', listen: true), isNull);
    await _until(() => guest.player.current?.fromJamHost ?? false);
    final song = guest.player.current!;
    expect(guest.user.isLiked(song), isFalse);

    // Liked and put in lists at once: one copy, everywhere the same.
    guest.user.like(song);
    final list = guest.user.createPlaylist('new', tracks: [song]);
    final other = guest.user.createPlaylist('other');
    expect(guest.user.addToPlaylist(other, song), isTrue);
    await _until(() => guest.user.isLiked(song) && list.trackIds.isNotEmpty && other.trackIds.isNotEmpty);
    final id = guest.user.likedIds.single;
    expect(id, endsWith(p.join('Jam', 'host song.mp3')));
    expect((list.trackIds.single, other.trackIds.single), (id, id));
    expect(File(id.substring(6)).readAsStringSync(), 'audio of host');
    expect(Directory(p.dirname(id.substring(6))).listSync(), hasLength(1));
    expect(guest.user.addToPlaylist(other, song), isFalse);
    final onPage = JamTrack(id: song.id.substring(4), title: song.title, artist: song.artist, file: true);
    expect(guest.jam.isSaved(onPage), isTrue); // the Jam page's heart knows too

    // The heart takes it out and back in, without another copy.
    guest.user.unlikeAll([song]);
    expect(guest.user.isLiked(song), isFalse);
    expect(guest.jam.saved, isEmpty);
    expect(File(id.substring(6)).existsSync(), isTrue);
    guest.user.toggleLike(song);
    await _until(() => guest.user.isLiked(song));
    expect(Directory(p.dirname(id.substring(6))).listSync(), hasLength(1));

    // Nothing of the Jam's address is saved.
    await guest.user.flush();
    for (final f in guest.root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.json'))) {
      expect(f.readAsStringSync(), allOf(isNot(contains('jam:')), isNot(contains('/jam/song'))), reason: f.path);
    }

    // After the Jam a song without a copy can't be had, and nothing broken is saved.
    await guest.jam.stop();
    await host.jam.stop();
    guest.user.like(Track(id: 'jam:file:gone', title: 'Gone', origin: TrackOrigin.link, uri: 'http://127.0.0.1:1/jam/song'));
    await _until(() => failed == 1);
    expect(guest.user.likedIds, [id]);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('two files with one name arriving at once are both kept whole', () async {
    final d = await _Device.open('twins');
    final a = StreamController<List<int>>(), b = StreamController<List<int>>();
    final first = d.files.save(a.stream, 'Track 01.mp3'), second = d.files.save(b.stream, 'Track 01.mp3');
    a.add('AAAA'.codeUnits);
    b.add('BB'.codeUnits);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    a.add('AAAA'.codeUnits);
    await a.close();
    final one = (await first)!;
    b.add('BB'.codeUnits);
    await b.close();
    final two = (await second)!;
    expect(File(one.path!).readAsStringSync(), 'AAAAAAAA');
    expect(File(two.path!).readAsStringSync(), 'BBBB');
    expect({for (final f in Directory(d.files.keepIn()).listSync()) p.basename(f.path)}, {'Track 01.mp3', 'Track 01 (2).mp3'});

    // One that breaks off leaves nothing behind.
    final broken = d.files.save(Stream.error(const SocketException('gone')), 'Track 02.mp3');
    await expectLater(broken, throwsA(isA<SocketException>()));
    expect(Directory(d.files.keepIn()).listSync(), hasLength(2));
  });

  test('host songs keep their place in a playlist, however late their copies come', () async {
    final d = await _Device.open('order');
    final waiting = <String, Completer<Track?>>{};
    final failed = <String>[], arrived = <String>[];
    d.user
      ..keepCopy = ((t) => (waiting[t.id] = Completer()).future)
      ..onCopyFailed = ((t) => failed.add(t.id))
      ..onCopyAdded = ((pl) => arrived.add(pl.name));
    Track host(String n) => Track(id: 'jam:file:$n', title: n, origin: TrackOrigin.link, uri: 'http://127.0.0.1:1/jam/song');
    Track online(String n) => Track(id: 'saavn:$n', title: n, origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n');
    Track copy(String n) => Track(id: 'local:/made/up/$n.mp3', title: n, origin: TrackOrigin.local, path: '/made/up/$n.mp3');
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    final list = d.user.createPlaylist('mix', tracks: [host('a'), online('b'), host('c'), host('x')]);
    expect(d.user.addToPlaylist(list, online('d')), isTrue);
    expect(d.user.addToPlaylist(list, host('c')), isFalse); // on its way already
    expect(list.trackIds, ['saavn:b', 'saavn:d']);
    waiting['jam:file:c']!.complete(copy('c'));
    await settle();
    expect(list.trackIds, ['saavn:b', copy('c').id, 'saavn:d']);
    waiting['jam:file:x']!.complete(null);
    waiting['jam:file:a']!.complete(copy('a'));
    await settle();
    expect(list.trackIds, [copy('a').id, 'saavn:b', copy('c').id, 'saavn:d']);
    expect(failed, ['jam:file:x']);
    expect(arrived, ['mix', 'mix']);

    // Deleted while it waits: nothing comes back.
    final gone = d.user.createPlaylist('gone', tracks: [host('e')]);
    d.user.deletePlaylist(gone);
    waiting['jam:file:e']!.complete(copy('e'));
    await settle();
    expect(d.user.playlists, [list]);
    expect(gone.trackIds, isEmpty);
  });

  test('the Jam page’s heart is full only while the song is liked and its file is there', () async {
    final host = await _Device.open('host'), guest = await _Device.open('guest');
    guest.user.keepCopy = guest.jam.keepCopy;
    host.player
      ..songs.add(host.library.tracks.single)
      ..playing = true;
    expect(await host.jam.startHosting(), isNull);
    expect(await guest.jam.join(host.jam.code!, 'G', listen: true), isNull);
    await _until(() => guest.player.current?.fromJamHost ?? false);
    final song = guest.player.current!;
    final onPage = JamTrack(id: song.id.substring(4), title: song.title, artist: song.artist, file: true);

    final list = guest.user.createPlaylist('p', tracks: [song]);
    await _until(() => list.trackIds.isNotEmpty);
    expect((guest.jam.isSaved(onPage), guest.user.isLiked(song)), (false, false));
    expect(await guest.jam.saveSong(onPage), isTrue);
    expect((guest.jam.isSaved(onPage), guest.user.isLiked(song)), (true, true));
    expect(guest.user.likedIds, list.trackIds); // the same copy
    guest.user.unlikeAll([song]);
    expect((guest.jam.isSaved(onPage), guest.user.isLiked(song)), (false, false));
    expect(await guest.jam.saveSong(onPage), isTrue);

    // The file is gone: it can be fetched again.
    final file = File(list.trackIds.single.substring(6))..deleteSync();
    expect((guest.jam.isSaved(onPage), guest.user.isLiked(song)), (false, false));
    expect(await guest.jam.saveSong(onPage), isTrue);
    expect(file.readAsStringSync(), 'audio of host');
    expect(guest.jam.isSaved(onPage), isTrue);
    await guest.jam.stop();
    await host.jam.stop();
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a Jam asks only the sources that are switched on', () async {
    final host = await _Device.open('host'), guest = await _Device.open('guest');
    final sources = [_Source('youtube'), _Source('saavn'), _Source('musify')];
    final jam = JamService(host.player, sources, files: host.files, findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])])
      ..sourceOn = (id) => id == 'saavn';
    expect(await jam.startHosting(), isNull);
    expect(await guest.jam.join(jam.code!, 'G'), isNull);
    await guest.jam.searchSongs('anything');
    expect([for (final s in sources) s.asked], [0, 1, 0]);
    // Nor for a song sent by its id.
    expect(await guest.jam.addFromAnywhere(Track(id: 'yt:abcdefghijk', title: 'T', origin: TrackOrigin.youtube, uri: 'x')), isNot(true));
    expect(host.player.songs, isEmpty);
    expect((sources.first.asked, sources.last.asked), (0, 0));
    await guest.jam.stop();
    await jam.stop();
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a file that can’t be sent goes as its upload link, when both allow that', () async {
    final host = await _Device.open('linkhost'), guest = await _Device.open('linkguest');
    addTearDown(() async {
      await guest.jam.stop();
      await host.jam.stop();
    });
    expect(await host.jam.startHosting(), isNull);
    expect(await guest.jam.join(host.jam.code!, 'G'), isNull);
    // A file that isn't there stands for one that doesn't get through.
    final gone = Track(id: 'local:/nowhere/x.mp3', title: 'Mine', artist: 'Me', origin: TrackOrigin.local, uri: '/nowhere/x.mp3', path: '/nowhere/x.mp3');
    guest.jam.uploadLink = (_) => 'https://files.catbox.moe/abc.mp3';
    guest.jam.useLinks = () => true;
    // The host hasn't turned it on: the address is left alone.
    expect(await guest.jam.addFromAnywhere(gone), isFalse);
    expect(host.player.songs, isEmpty);
    host.jam.useLinks = () => true;
    expect(await guest.jam.addFromAnywhere(gone), isTrue);
    expect(host.player.songs.single.uri, 'https://files.catbox.moe/abc.mp3');
    // The online song it was matched with can't be found: the link still goes.
    guest.jam.onlineCopy = (_) => Track(id: 'gone:1', title: 'Mine', artist: 'Me', origin: TrackOrigin.saavn);
    host.jam.useLinks = () => false;
    expect(await guest.jam.addFromAnywhere(gone), isFalse);
    host.jam.useLinks = () => true;
    expect(await guest.jam.addFromAnywhere(gone), isTrue);
    guest.jam.onlineCopy = null;
    guest.jam.uploadLink = (_) => 'https://example.com/other.mp3';
    expect(await guest.jam.addFromAnywhere(gone), isFalse);
    expect(host.player.songs, hasLength(2));
  });

  test('a listening guest plays the host’s own files straight from the host, with seeking', () async {
    final host = await _Device.open('host'), guest = await _Device.open('guest');
    addTearDown(() async {
      await guest.jam.stop();
      await host.jam.stop();
    });
    final theirs = host.library.tracks.single;
    final bytes = List<int>.generate(1000, (i) => i % 251);
    File(theirs.uri!).writeAsBytesSync(bytes);
    expect(await host.jam.startHosting(), isNull);
    await host.player.playQueue([theirs]);
    host.player.playing = true;
    expect(await guest.jam.join(host.jam.code!, 'G', listen: true), isNull);
    await _until(() => guest.player.current != null);
    final uri = Uri.parse(guest.player.current!.uri!);
    expect(uri.host, '127.0.0.1');

    Future<(int, List<int>, String?)> get(String? range, {bool key = true}) async {
      final c = HttpClient();
      try {
        final r = await c.getUrl(key ? uri : uri.replace(queryParameters: {'id': uri.queryParameters['id']!}));
        if (range != null) r.headers.set(HttpHeaders.rangeHeader, range);
        final res = await r.close();
        final body = <int>[];
        await for (final part in res) {
          body.addAll(part);
        }
        return (res.statusCode, body, res.headers.value(HttpHeaders.contentRangeHeader));
      } finally {
        c.close(force: true);
      }
    }

    expect((await get(null)).$2, bytes);
    final part = await get('bytes=100-199');
    expect(part.$1, 206);
    expect(part.$2, bytes.sublist(100, 200));
    expect(part.$3, 'bytes 100-199/1000');
    expect((await get('bytes=-10')).$2, bytes.sublist(990));
    expect((await get('bytes=900-')).$2, bytes.sublist(900));
    expect((await get('bytes=5000-')).$1, 416);
    expect((await get(null, key: false)).$1, 403);
  });
}
