import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/archive_account.dart';
import 'package:arion/services/login_sync.dart';
import 'package:arion/services/pairing.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/podcasts.dart' show PodcastShow;
import 'package:arion/sources/resolver.dart';
import 'package:arion/services/genre_lookup.dart';
import 'package:arion/services/jam.dart' show LocalAddress, decodeJamCode;
import 'package:arion/services/library.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/sync_merge.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:arion/services/user_library.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart' show readMetadata;
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _Player implements SyncPlayer {
  Map<String, dynamic>? session, adopted;
  @override
  bool playing = false;
  @override
  Map<String, dynamic>? sessionSnapshot() => session;
  @override
  Future<void> adoptSession(Map<String, dynamic> s) async {
    adopted = s;
    await adopting?.call();
  }

  /// Holds up the answer to another device's sync.
  Future<void> Function()? adopting;

  Map<String, dynamic>? now, taken;
  final pressed = <(String, num?)>[];
  bool takes = true;
  @override
  Map<String, dynamic>? nowPlaying() => now;
  @override
  Future<bool> remote(String action, num? value, {String? only}) async {
    pressed.add((action, value));
    return true;
  }

  @override
  bool jamOn = false;
  @override
  int playRequests = 0;
  @override
  Future<bool> takeSession(Map<String, dynamic> s, {int? since}) async {
    // As the real one does, whether or not it works out.
    playRequests++;
    if (takes) taken = s;
    return takes;
  }
}

class _Device {
  late final Directory root, music;
  late final UserLibrary user;
  late final LibraryService library;
  late final PodcastLibrary podcasts;
  late final SettingsService settings;
  late final ArchiveAccount archive;
  late final DeviceSyncService sync;
  late final ListeningHistory history;
  bool records = true;
  void Function()? onRecords;
  final player = _Player();
  late final downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), downloadedPath: (t) => user.downloadedPath(t));

  late final LyricsService lyrics;

  static Future<_Device> open(String name, {Future<List<String>> Function()? candidates, DateTime Function()? now, int mostAsked = 2000}) async {
    final d = _Device();
    d.root = Directory.systemTemp.createTempSync('arion_sync_$name');
    d.music = Directory(p.join(d.root.path, 'Music'))..createSync();
    final data = Directory(p.join(d.root.path, 'data'))..createSync();
    d.user = await UserLibrary.load(directory: data);
    d.library = LibraryService(d.user, artworkDirectory: Directory(p.join(data.path, 'covers')));
    d.downloads.onDownloaded = d.user.markDownloaded;
    d.podcasts = await PodcastLibrary.load(data);
    // Each device its own.
    SharedPreferences.setMockInitialValues({});
    SharedPreferences.resetStatic();
    d.settings = SettingsService(await SharedPreferences.getInstance());
    d.archive = ArchiveAccount(await SharedPreferences.getInstance());
    d.history = await ListeningHistory.load(File(p.join(data.path, 'history.json')));
    d.sync = DeviceSyncService(
      directory: data,
      user: d.user,
      library: d.library,
      podcasts: d.podcasts,
      settings: d.settings,
      logins: LoginSync(d.settings, d.archive),
      lyrics: d.lyrics = LyricsService(dir: () async => data),
      player: d.player,
      downloads: d.downloads,
      history: d.history,
      recordsHistory: () {
        d.onRecords?.call();
        return d.records;
      },
      folders: () => [d.music.path],
      incoming: () => p.join(d.music.path, 'Synced'),
      deviceName: name,
      bindAddress: InternetAddress.loopbackIPv4,
      discovery: false,
      findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])],
      candidates: candidates,
      now: now,
      mostAsked: mostAsked,
    );
    await d.sync.start();
    await d.library.scan([d.music.path]);
    return d;
  }

  Future<void> song(String name) async {
    File(p.join(music.path, '$name.mp3')).writeAsStringSync('audio of $name');
    await library.scan([music.path]);
  }

  Track local(String name) => library.tracks.singleWhere((t) => t.isLocal && t.path!.endsWith('$name.mp3'));
  List<String> get liked => [for (final t in library.liked) t.title]..sort();
}

Track online(String id) => Track(id: 'saavn:$id', title: id, artist: 'x', origin: TrackOrigin.saavn, uri: 'https://example.com/$id');

/// A way to a device that can go silent, see the tests that use it.
class _Lane {
  _Lane._(this._server, this._to, this._when);
  final ServerSocket _server;
  final int _to;
  final String _when;
  bool silent = false;
  bool _done = false;

  /// Connections tried so far.
  int asked = 0;
  int get port => _server.port;

  static Future<_Lane> open(int to, String when) async {
    final lane = _Lane._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), to, when);
    final open = <Socket>[];
    addTearDown(() async {
      await lane._server.close();
      for (final socket in open) {
        socket.destroy();
      }
    });
    lane._server.listen((from) async {
      lane.asked++;
      open.add(from);
      from.done.ignore();
      if (lane.silent) return from.listen((_) {}, onError: (_) {}).asFuture<void>().ignore();
      final on = await Socket.connect(InternetAddress.loopbackIPv4, lane._to);
      open.add(on);
      on.done.ignore();
      var lost = false;
      from.listen((data) {
        if (!lane._done && String.fromCharCodes(data).startsWith(lane._when)) lane.silent = lane._done = true;
        lost = lost || lane.silent;
        if (!lost) on.add(data);
      }, onDone: on.destroy, onError: (_) => on.destroy());
      on.listen((data) {
        lost = lost || lane.silent;
        if (!lost) from.add(data);
      }, onDone: () => lost ? null : from.close(), onError: (_) {});
    });
    return lane;
  }
}

Future<void> _sync(_Device mac, _Device phone) async {
  while (phone.sync.busy || mac.sync.busy) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  await phone.sync.syncNow(force: true);
}

void main() {
  test('what both changed is merged, removals included', () {
    final merged = merge3({'a': 1, 'b': 1, 'c': 1}, {'a': 1, 'c': 2, 'd': 1}, {'a': 1, 'b': 1, 'e': 1});
    // b was removed here, c changed here though removed there.
    expect(merged, {'a': 1, 'c': 2, 'd': 1, 'e': 1});
  });

  test('artist names you corrected hold on both devices, the last choice too', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    mac.settings.setArtistNames(['nick cave & warren ellis'], ['simon & garfunkel']);
    phone.settings.setArtistNames(['earth, wind & fire'], const []);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    for (final d in [mac, phone]) {
      expect(d.settings.artistsTogether, unorderedEquals(['nick cave & warren ellis', 'earth, wind & fire']));
      expect(d.settings.artistsApart, ['simon & garfunkel']);
    }
    phone.settings.setArtistNames(['earth, wind & fire'], ['simon & garfunkel', 'nick cave & warren ellis']);
    await _sync(mac, phone);
    for (final d in [mac, phone]) {
      expect(d.settings.artistsTogether, ['earth, wind & fire']);
      expect(d.settings.artistsApart, unorderedEquals(['simon & garfunkel', 'nick cave & warren ellis']));
    }
    // A device without any, or an older Arion, takes none away.
    mac.settings.setArtistNames(const [], const []);
    mac.user.like(online('one'));
    await _sync(mac, phone);
    expect(phone.liked, ['one']);
    expect(phone.settings.artistsTogether, ['earth, wind & fire']);
  });

  test('settings about you are shared, the device’s own are not, and one switch is enough', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    final photo = base64Encode(img.encodeJpg(img.Image(width: 8, height: 8)));
    mac.settings
      ..setSourceEnabled('musify', false)
      ..featuredArtists = 'list'
      ..shareName = 'Fern'
      ..profilePicture = photo
      ..eqOn = true
      ..pureBlack = true
      ..wifiOnlyDownloads = true
      ..cleanNamesInFiles = true;
    phone.settings.preferFlac = true;
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    for (final d in [mac, phone]) {
      final s = d.settings;
      expect((s.sourceEnabled('musify'), s.featuredArtists, s.shareName, s.profilePicture, s.preferFlac), (false, 'list', 'Fern', photo, true));
    }
    final s = phone.settings;
    expect((s.eqOn, s.pureBlack, s.wifiOnlyDownloads, s.cleanNamesInFiles), (false, false, false, false));

    // Taken back on either device, it is on the other too.
    phone.settings
      ..profilePicture = ''
      ..setSourceEnabled('musify', true)
      ..preferFlac = false;
    await _sync(mac, phone);
    expect((mac.settings.profilePicture, mac.settings.sourceEnabled('musify'), mac.settings.preferFlac), ('', true, false));

    // Off on one is off on both: neither gives nor takes, and nothing is undone.
    mac.settings.syncSettings = false;
    mac.settings.shareName = 'Mac';
    phone.settings.featuredArtists = 'move';
    phone.settings.setArtistNames(['earth, wind & fire'], const []);
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect((mac.settings.shareName, mac.settings.featuredArtists), ('Mac', 'list'));
    expect((phone.settings.shareName, phone.settings.featuredArtists), ('Fern', 'move'));
    expect(mac.settings.artistsTogether, ['earth, wind & fire']);
    expect(phone.settings.syncSettings, isFalse);

    // On again from the other one, whose settings then go along.
    phone.settings.syncSettings = true;
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect(mac.settings.syncSettings, isTrue);
    for (final d in [mac, phone]) {
      expect(d.settings.featuredArtists, 'move');
    }
    expect(mac.settings.shareName, phone.settings.shareName);
  });

  test('chosen lyrics, their timing and turned down suggestions are on both devices, taking back included', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    final online = Track(id: 'saavn:1', title: 'On', artist: 'x', origin: TrackOrigin.saavn, uri: 'https://x.invalid/1');
    for (final d in [mac, phone]) {
      await d.song('Mine');
    }
    Track file(_Device d) => d.library.tracks.single;
    await mac.lyrics.choose(online, LyricsEntry({'syncedLyrics': '[00:01.00]chosen'}));
    await mac.lyrics.setShift(file(mac), const Duration(seconds: 2));
    mac.settings.turnDown('liked', 'song a');
    phone.settings.turnDown('liked', 'song b');
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect(phone.lyrics.isChosen(online), isTrue);
    expect((await phone.lyrics.get(online))!.synced!.single.text, 'chosen');
    expect(phone.lyrics.shiftOf(file(phone)), const Duration(seconds: 2));
    for (final d in [mac, phone]) {
      expect(d.settings.turnedDown('liked'), {'song a', 'song b'});
    }

    await phone.lyrics.unchoose(online);
    await phone.lyrics.setShift(online, const Duration(seconds: 1));
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect([mac.lyrics.isChosen(online), mac.lyrics.shiftOf(online)], [false, const Duration(seconds: 1)]);
    expect(mac.lyrics.shiftOf(file(mac)), const Duration(seconds: 2));
  });

  test('logins are shared, signing out is not, and none is left in sync’s files', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    mac.settings.connectListenBrainz('secret-token', 'fern');
    await mac.archive.takeLogin('fern%40mail', 'secret-sig', 'Fern', 5);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    expect((phone.settings.listenBrainzToken, phone.settings.listenBrainzUser), ('secret-token', 'fern'));
    expect(phone.archive.headers, mac.archive.headers);
    expect(phone.archive.screenname, 'Fern');
    for (final d in [mac, phone]) {
      for (final file in d.root.listSync(recursive: true).whereType<File>()) {
        expect(utf8.decode(file.readAsBytesSync(), allowMalformed: true), isNot(contains('secret-')), reason: file.path);
      }
    }

    // Signed out here stays signed out here, and signed in there.
    phone.settings.connectListenBrainz('', '');
    await phone.archive.signOut();
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect((phone.settings.listenBrainzToken, phone.archive.signedIn), ('', false));
    expect((mac.settings.listenBrainzToken, mac.archive.signedIn), ('secret-token', true));

    // A newer login, by itself.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    mac.settings.connectListenBrainz('secret-other', 'moss');
    for (var i = 0; i < 100 && phone.settings.listenBrainzUser.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(phone.settings.listenBrainzUser, 'moss');

    // Not with the switch off, nor anything that is no login.
    mac.settings.syncSettings = false;
    expect(LoginSync(mac.settings, mac.archive).toSync(), isEmpty);
    phone.settings.syncSettings = true;
    await LoginSync(phone.settings, phone.archive).take({
      'listenBrainz': {'token': 'a\r\nHost: b', 'name': 'x', 'at': 1 << 50},
      'archive': {'user': 'a', 'sig': '', 'name': 'x', 'at': 1 << 50},
    });
    expect((phone.settings.listenBrainzUser, phone.archive.signedIn), ('moss', false));
  });

  test('signing in after a login from a device whose clock runs ahead still counts as newer', () async {
    final d = await _Device.open('late');
    addTearDown(d.sync.stop);
    final ahead = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch;
    d.settings.connectListenBrainz('a', 'fern', at: ahead);
    d.settings.connectListenBrainz('b', 'moss');
    expect(d.settings.listenBrainzAt, greaterThan(ahead));
    await d.archive.takeLogin('u', 's', 'Fern', ahead);
    await d.archive.signOut();
    expect(d.archive.changedAt, greaterThan(ahead));
  });

  test('a setting that makes no sense isn’t taken from another device', () async {
    SharedPreferences.setMockInitialValues({});
    SharedPreferences.resetStatic();
    final settings = SettingsService(await SharedPreferences.getInstance());
    settings.applySync({}, {'setting:genreLimit': 'many', 'setting:profilePicture': 'x', 'setting:downloadFolder': '/etc', 'setting:preferFlac': true});
    expect((settings.genreLimit, settings.profilePicture, settings.preferFlac), (GenreLookup.defaultLimit, '', true));
    expect(settings.downloadFolder, isNot('/etc'));
  });

  test('tags written into a file are written into the other device’s copy', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    final file = File(p.join(mac.music.path, 'song.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    await mac.library.scan([mac.music.path]);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    Track on(_Device d) => d.library.tracks.singleWhere((t) => t.isLocal);
    String path(_Device d) => on(d).path!;

    Future<void> edit(_Device d, String title, {List<String>? genres}) async {
      final track = on(d);
      await TrackMetadata.write(track.path!, title: title, artist: 'Ferry', album: 'Crossing', genres: genres);
      d.user.noteFileEdit(track.copyWith(title: title, artist: 'Ferry', album: 'Crossing', genres: genres), genres: genres);
      await d.library.scan([d.music.path]);
    }

    final told = <String>[];
    phone.sync.onRetagged = (t) => told.add(t.title);
    await edit(mac, 'Harbour', genres: ['Folk']);
    await _sync(mac, phone);
    expect((on(phone).title, on(phone).artist, on(phone).album), ('Harbour', 'Ferry', 'Crossing'));
    expect(readMetadata(File(path(phone))).title, 'Harbour');
    expect(TrackMetadata.genresIn(File(path(phone))), ['Folk']);
    expect(told, ['Harbour']);
    // Still one song on each.
    await _sync(mac, phone);
    expect(told, ['Harbour']);
    expect(phone.library.tracks.where((t) => t.isLocal), hasLength(1));

    // And back, the genre staying.
    await edit(phone, 'Pier');
    await _sync(mac, phone);
    expect(readMetadata(file).title, 'Pier');
    expect(TrackMetadata.genresIn(file), ['Folk']);

    // Another recording in its place keeps its own tags.
    file.writeAsBytesSync([for (var i = 0; i < 30; i++) ...[0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 7)]]);
    await TrackMetadata.write(file.path, title: 'Else', artist: 'Someone', album: 'Other');
    await mac.library.scan([mac.music.path]);
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect(readMetadata(file).title, 'Else');
    expect({for (final t in phone.library.tracks) t.title}, {'Pier', 'Else'});
  });

  test('tags that can’t be written now don’t undo the edit they came from', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    File(p.join(mac.music.path, 'song.mp3')).writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
    await mac.library.scan([mac.music.path]);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    Track on(_Device d) => d.library.tracks.singleWhere((t) => t.isLocal);
    String title(_Device d) => readMetadata(File(on(d).path!)).title!;
    Future<void> edit(_Device d, String title) async {
      final track = on(d);
      await TrackMetadata.write(track.path!, title: title, artist: 'Ferry', album: 'Crossing', genres: ['Folk']);
      d.user.noteFileEdit(track.copyWith(title: title, artist: 'Ferry', album: 'Crossing', genres: ['Folk']), genres: ['Folk']);
      await d.library.scan([d.music.path]);
    }

    // The first tags it gets, then a change of tags both have.
    for (final (now, before) in [('Harbour', null), ('Pier', 'Harbour')]) {
      await edit(mac, now);
      phone.sync.beforeRetag = () => throw const FileSystemException('in use');
      await _sync(mac, phone);
      await _sync(mac, phone);
      expect(title(mac), now);
      if (before != null) expect(title(phone), before);
      phone.sync.beforeRetag = null;
      await _sync(mac, phone);
      await _sync(mac, phone);
      expect((title(mac), title(phone)), (now, now));
    }
    // An edit made here meanwhile is the newer one.
    await edit(mac, 'Quay');
    phone.sync.beforeRetag = () => throw const FileSystemException('in use');
    await _sync(mac, phone);
    phone.sync.beforeRetag = null;
    await edit(phone, 'Mole');
    await _sync(mac, phone);
    await _sync(mac, phone);
    expect((title(mac), title(phone)), ('Mole', 'Mole'));
  });

  test('two devices sending changes at once both keep theirs', () async {
    final all = [for (final name in ['one', 'two', 'three']) await _Device.open(name)]..sort((a, b) => a.sync.id.compareTo(b.sync.id));
    addTearDown(() async {
      for (final d in all) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    // The one with the highest id answers while it is busy, too.
    final [first, second, middle] = all;
    for (final d in [first, second]) {
      expect(await middle.sync.showCode(), isNull);
      expect(await d.sync.pair(middle.sync.code!), isNull);
      await _sync(middle, d);
    }
    final list = middle.user.createPlaylist('Shared');
    middle.user.addToPlaylist(list, online('x'));
    for (final d in [first, second]) {
      await _sync(middle, d);
    }
    List<String> songs(_Device d) => [...d.user.playlists.single.trackIds]..sort();
    expect(songs(first) + songs(second), ['saavn:x', 'saavn:x']);
    first.user.addToPlaylist(first.user.playlists.single, online('y'));
    second.user.addToPlaylist(second.user.playlists.single, online('z'));
    // Lets both read the playlist before either changes it, if they can.
    var waiting = 0;
    middle.sync.beforeApply = () async {
      waiting++;
      for (var i = 0; i < 25 && waiting < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    };
    await Future.wait([first.sync.syncNow(force: true), second.sync.syncNow(force: true)]);
    middle.sync.beforeApply = null;
    expect(songs(middle), ['saavn:x', 'saavn:y', 'saavn:z']);
    for (var i = 0; i < 2; i++) {
      for (final d in [first, second]) {
        await _sync(middle, d);
      }
    }
    for (final d in all) {
      expect(songs(d), ['saavn:x', 'saavn:y', 'saavn:z']);
    }
  });

  test('edited file tags are still to be sent after a restart', () async {
    final dir = Directory.systemTemp.createTempSync('arion_tags');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    user.noteFileEdit(Track(id: 'local:/a.mp3', title: 'Pier', artist: 'Ferry', album: 'Crossing', origin: TrackOrigin.local), genres: ['Folk']);
    await user.flush();
    final again = await UserLibrary.load(directory: dir);
    expect(again.syncState((id) => 'file:a', const {})['filetags:file:a'],
        {'title': 'Pier', 'artist': 'Ferry', 'album': 'Crossing', 'genres': ['Folk']});
  });

  test('a changed artist name is sent by itself', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    phone.settings.setArtistNames(['earth, wind & fire'], const []);
    for (var i = 0; i < 100 && mac.settings.artistsTogether.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(mac.settings.artistsTogether, ['earth, wind & fire']);
  });

  test('what changes while a round is being finished is sent in the next one', () async {
    for (final onPhone in [true, false]) {
      final mac = await _Device.open('mac'), phone = await _Device.open('phone');
      addTearDown(() async {
        for (final d in [mac, phone]) {
          await d.sync.stop();
        }
      });
      expect(await mac.sync.showCode(), isNull);
      expect(await phone.sync.pair(mac.sync.code!), isNull);
      final here = onPhone ? phone : mac, there = onPhone ? mac : phone;
      there.user.like(online('first'));
      // Once what was there has arrived here, and before the round is over.
      here.onRecords = () {
        if (here.liked.length != 1) return;
        here.onRecords = null;
        here.user.like(online('meanwhile'));
      };
      await pumpEventQueue();
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow();
      await phone.sync.syncNow();
      expect(there.liked, ['first', 'meanwhile'], reason: onPhone ? 'changed on the phone' : 'changed on the Mac');
    }
  });

  test('a code from someone who doesn’t know it pairs nothing', () async {
    final mac = await _Device.open('mac');
    addTearDown(mac.sync.stop);
    expect(await mac.sync.showCode(), isNull);
    final address = decodeJamCode(mac.sync.code!)!;
    final http = HttpClient();
    addTearDown(http.close);
    Future<(int, String)> send(String path, Map<String, Object> body) async {
      final request = await http.postUrl(Uri(scheme: 'http', host: '127.0.0.1', port: address.port, path: path));
      request.write(jsonEncode(body));
      final response = await request.close();
      return (response.statusCode, await utf8.decoder.bind(response).join());
    }

    // As an earlier Arion asks, and with a wrong code.
    expect((await send('/pair', {'token': address.token, 'id': '0123456789abcdef', 'name': 'x', 'port': 1, 'public': '5'})).$1, 403);
    final guess = Pairing((address.token + 1) % 65536, typing: true);
    final (status, said) = await send('/pair', {'v': 2, 'id': '0123456789abcdef', 'name': 'x', 'port': 1, 'public': guess.public});
    expect(status, 200);
    final j = jsonDecode(said) as Map;
    final key = guess.key(j['public'] as String, ['0123456789abcdef', 'x', 1, j['id'] as String, j['name'] as String]);
    expect((await send('/pair-confirm', {'public': guess.public, 'proof': Pairing.proof(key, 'typing')})).$1, 403);
    expect(mac.sync.devices, isEmpty);
  });

  test('more listening time on a play already sent is sent too', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Future<void> sync() async {
      await pumpEventQueue();
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow();
    }

    Object? heardThere() => ((mac.history.toSync((id) => id)['plays'] as List).singleOrNull as List?)?.elementAtOrNull(2);
    final at = phone.history.record(online('one'));
    phone.history.heard('saavn:one', at, const Duration(seconds: 30));
    await sync();
    await sync();
    expect(heardThere(), 30000);
    // Only the time changes, and no sync is forced.
    phone.history.heard('saavn:one', at, const Duration(seconds: 90));
    phone.history.saveHeard();
    await sync();
    expect(heardThere(), 90000);
  });

  test('a Jam host’s files stay out of what paired devices get, and are not taken from them', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Future<void> sync(_Device from) async {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await from.sync.syncNow(force: true);
    }

    final theirs = Track(id: 'jam:file:ab', title: 'Host song', origin: TrackOrigin.link, uri: 'http://192.168.0.2:1/jam/song?key=secret').toJson();
    final now = DateTime.now().millisecondsSinceEpoch;
    // On the host's song: the phone keeps what it had.
    mac.player.session = {'at': now, 'order': [theirs], 'original': ['jam:file:ab'], 'index': 0, 'positionMs': 1};
    await sync(mac);
    await sync(phone);
    expect(phone.player.adopted, isNull);
    // On another song: only that one's queue, still in step.
    mac.player.session = {
      'at': now + 1,
      'order': [theirs, online('one').toJson(), theirs, online('two').toJson()],
      'original': ['jam:file:ab', 'saavn:one'],
      'queued': [2, 3],
      'index': 1,
      'positionMs': 1,
    };
    await sync(mac);
    final got = phone.player.adopted!;
    expect(jsonEncode(got), allOf(isNot(contains('secret')), isNot(contains('jam:'))));
    expect([for (final t in got['order'] as List) (t as Map)['id']], ['saavn:one', 'saavn:two']);
    expect(got['index'], 0);
    expect(got['queued'], [1]);
    expect(got['original'], ['saavn:one']);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('two paired devices keep each other up to date', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    await mac.song('Mine');
    await phone.song('Yours');
    mac.user.like(online('one'));
    mac.user.like(mac.local('Mine'));
    final mix = mac.user.createPlaylist('Road', tracks: [online('two'), mac.local('Mine')]);
    phone.user.like(online('three'));

    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair('0000-0000-0000-1'), isNotNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    expect(mac.sync.code, isNull);
    expect(mac.sync.devices.single.name, 'phone');

    Future<void> sync() async {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow(force: true);
    }

    await sync();
    for (final d in [mac, phone]) {
      expect(d.liked, ['Mine', 'one', 'three']);
      expect(d.library.tracks.where((t) => t.isLocal).map((t) => t.title).toList()..sort(), ['Mine', 'Yours']);
      expect([for (final id in d.user.playlists.single.trackIds) d.library.byId(id)!.title], ['two', 'Mine']);
    }
    expect(phone.sync.devices.single.syncedAt, isNotNull);

    // Removing, renaming and adding travel both ways.
    phone.user.unlike(online('one'));
    phone.user.setPlaylistDetails(phone.user.playlists.single, name: 'Trip');
    mac.user.addToPlaylist(mix, online('four'));
    mac.podcasts.applySync({}, {'pos:podcast:x': {'ms': 90000, 'track': null}});
    mac.player.session = {
      'at': 5000, 'order': [mac.local('Mine').toJson()], 'index': 0, 'positionMs': 42000,
    };
    await sync();
    for (final d in [mac, phone]) {
      expect(d.liked, ['Mine', 'three']);
      expect(d.user.playlists.single.name, 'Trip');
      expect(d.user.playlists.single.trackIds, hasLength(3));
      expect(d.podcasts.syncState()['pos:podcast:x'], isNotNull);
    }
    // The phone shows the Mac's song where it was left, with its own file.
    expect(phone.player.adopted!['positionMs'], 42000);
    expect((phone.player.adopted!['order'] as List).single['path'], startsWith(phone.music.path));

    final transient = Track(id: 'jam:file:temporary', title: 'Host file', origin: TrackOrigin.link, uri: 'http://example.invalid/jam/song?key=secret');
    phone.player.adopted = null;
    mac.player.session = {'at': 6000, 'order': [transient.toJson()], 'index': 0};
    await sync();
    expect(phone.player.adopted, isNull);
    mac.player.session = {
      'at': 7000, 'order': [transient.toJson(), online('one').toJson(), transient.toJson(), online('two').toJson()],
      'index': 1, 'queued': [2, 3], 'original': [transient.id, online('one').id],
      'context': {'kind': 'online', 'title': 'Mixed', 'tracks': [transient.id, online('one').id, mac.local('Mine').id]},
    };
    await sync();
    expect(phone.player.adopted!['index'], 0);
    expect(phone.player.adopted!['queued'], [1]);
    expect(phone.player.adopted!['original'], ['saavn:one']);
    expect(phone.player.adopted!['context']['tracks'], ['saavn:one', phone.local('Mine').id]);
    expect(jsonEncode(phone.player.adopted), isNot(contains('secret')));

    // New tags in a file don't make it another song.
    File(mac.local('Yours').path!).writeAsStringSync('audio of Yours, retagged');
    mac.user.like(mac.local('Yours'));
    await mac.library.scan([mac.music.path]);
    await sync();
    expect(phone.liked, ['Mine', 'Yours', 'three']);
    expect(phone.library.tracks.where((t) => t.isLocal), hasLength(2));
    mac.user.unlike(mac.local('Yours'));
    await sync();
    expect(phone.liked, ['Mine', 'three']);

    // A file you delete stays deleted here and isn't taken from the other.
    File(phone.local('Mine').path!).deleteSync();
    await phone.library.scan([phone.music.path]);
    await sync();
    await sync();
    expect(phone.library.tracks.where((t) => t.title == 'Mine' && t.isLocal), isEmpty);
    expect(mac.library.tracks.where((t) => t.title == 'Mine' && t.isLocal), hasLength(1));
    expect(mac.liked, ['Mine', 'three']);
    expect(mac.user.playlists.single.trackIds, hasLength(3));

    mac.user.deletePlaylist(mac.user.playlists.single);
    await sync();
    expect(phone.user.playlists, isEmpty);
    expect(mac.user.playlists, isEmpty);

    for (final d in [mac, phone]) {
      await d.sync.stop();
      await d.user.flush();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a picture that can’t be read is not taken off the other device', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // The binding would answer every request itself; these go over loopback.
    HttpOverrides.global = null;
    final support = Directory.systemTemp.createTempSync('arion_sync_support');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => support.path);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
      support.deleteSync(recursive: true);
    });
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Future<void> sync() async {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow(force: true);
    }

    final mix = mac.user.createPlaylist('Road', tracks: [online('one')]);
    await mac.user.setPlaylistCover(mix, Uint8List.fromList([1, 2, 3]));
    await mac.user.setCover('saavn:one', Uint8List.fromList([4, 5, 6]));
    await sync();
    final theirs = phone.user.playlists.single;
    expect(File(theirs.cover!).readAsBytesSync(), [1, 2, 3]);

    // The phone loses track of its files, as after its folder moved.
    File(theirs.cover!).deleteSync();
    File(phone.user.coverPath('saavn:one')!).deleteSync();
    phone.user.setPlaylistDetails(theirs, name: 'Trip');
    await sync();
    await sync();
    expect(mac.user.playlists.single.name, 'Trip');
    expect(File(mac.user.playlists.single.cover!).readAsBytesSync(), [1, 2, 3]);
    expect(File(mac.user.coverPath('saavn:one')!).readAsBytesSync(), [4, 5, 6]);

    // Removing one on purpose still travels.
    await mac.user.setPlaylistCover(mac.user.playlists.single, null);
    mac.user.removeCover('saavn:one');
    await sync();
    expect(phone.user.playlists.single.cover, isNull);
    expect(phone.user.coverPath('saavn:one'), isNull);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('where a moved device is looked for: the local network, not the mobile one', () {
    final hosts = lanHosts(const [
      LocalAddress('en0', [192, 168, 5, 20]),
      LocalAddress('pdp_ip0', [10, 9, 8, 7]),
    ]);
    // Its own block first, then the three beside it; never itself.
    expect(hosts.first, '192.168.5.1');
    expect(hosts, contains('192.168.4.117'));
    expect(hosts, hasLength(4 * 254 - 1));
    expect(hosts, isNot(contains('192.168.5.20')));
    expect(hosts.any((h) => h.startsWith('10.')), isFalse);
    expect(lanHosts(const [LocalAddress('lo', [127, 0, 0, 1])]), isEmpty);
  });

  test('paired devices find each other again after a network change', () async {
    Future<List<String>> here() async => ['127.0.0.1'];
    final mac = await _Device.open('mac', candidates: here), phone = await _Device.open('phone', candidates: here);
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    while (phone.sync.busy || mac.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // Both still hold the address the other had on the last network.
    phone.sync.devices.single.host = '127.0.0.9';
    mac.sync.devices.single.host = '127.0.0.9';
    mac.user.like(online('later'));
    for (var i = 0; i < 100 && !phone.liked.contains('later'); i++) {
      await phone.sync.syncNow(force: true);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(phone.liked, ['later']);
    expect(phone.sync.devices.single.host, '127.0.0.1');
    expect(mac.sync.devices.single.host, '127.0.0.1');
  }, timeout: const Timeout(Duration(seconds: 50)));

  group('a device that leaves in the middle', () {
    /// Reaches [to] through a network that goes silent once [when] is sent:
    /// nothing arrives any more and nothing says so, as when leaving Wi-Fi.
    Future<_Lane> lane(int to, String when) => _Lane.open(to, when);

    Future<(_Device, _Device)> pair(int files) async {
      final mac = await _Device.open('mac'), phone = await _Device.open('phone');
      addTearDown(() async {
        for (final d in [mac, phone]) {
          await d.sync.stop();
        }
      });
      expect(await mac.sync.showCode(), isNull);
      expect(await phone.sync.pair(mac.sync.code!), isNull);
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      phone.sync.watchEvery = mac.sync.watchEvery = const Duration(milliseconds: 200);
      phone.sync.watchWait = mac.sync.watchWait = const Duration(milliseconds: 300);
      for (var i = 0; i < files; i++) {
        File(p.join(mac.music.path, 'song $i.mp3')).writeAsStringSync('audio number $i');
      }
      await mac.library.scan([mac.music.path]);
      return (mac, phone);
    }

    test('while the other copies music, doesn’t hold up sync for an hour', () async {
      final (mac, phone) = await pair(0);
      final way = await lane(phone.sync.devices.single.port, 'POST /pull');
      phone.sync.devices.single.port = way.port;
      phone.user.like(online('one'));
      await phone.sync.syncNow(force: true).timeout(const Duration(seconds: 10));
      expect((phone.sync.busy, phone.sync.devices.single.reachable), (false, false));

      // Back on the network: it goes on at once.
      way.silent = false;
      await phone.sync.syncNow();
      await phone.sync.syncNow();
      expect(mac.liked, ['one']);
    });

    test('one that only takes long is waited for', () async {
      final (mac, phone) = await pair(0);
      // Reading its folders, for many times as long as the check allows.
      final slow = Completer<void>();
      File(p.join(phone.music.path, 'own.mp3')).writeAsStringSync('audio of own');
      await phone.library.scan([phone.music.path]);
      mac.sync.beforePull = () => slow.future;
      final round = phone.sync.syncNow(force: true);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(phone.sync.busy, isTrue);
      slow.complete();
      await round;
      expect(mac.library.tracks.where((t) => t.isLocal), hasLength(1));
      expect(phone.sync.devices.single.reachable, isTrue);
    });

    test('while its music is copied, isn’t asked for every other song first', () async {
      final (mac, phone) = await pair(40);
      final way = await lane(phone.sync.devices.single.port, 'GET /file/3');
      phone.sync.devices.single.port = way.port;
      phone.sync.fileWait = const Duration(milliseconds: 500);
      await phone.sync.syncNow(force: true).timeout(const Duration(seconds: 10));
      final before = way.asked;
      expect(phone.library.tracks.where((t) => t.isLocal).length, lessThan(40));
      expect(before, lessThan(20));

      way.silent = false;
      phone.sync.devices.single.port = way.port;
      await phone.sync.syncNow();
      phone.sync.devices.single.port = way.port;
      await phone.sync.syncNow();
      expect(phone.library.tracks.where((t) => t.isLocal), hasLength(40));
      expect(mac.library.tracks.where((t) => t.isLocal), hasLength(40));
    });
  });

  test('paired devices share what was played, once each', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Future<void> sync() async {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await mac.sync.syncNow(force: true);
    }

    await mac.song('mine');
    await sync();
    await phone.library.scan([phone.music.path]);

    // One second apart: two plays never share a time.
    final start = DateTime.now().subtract(const Duration(hours: 1));
    final onMac = mac.history.record(online('one'), start);
    mac.history.heard('saavn:one', onMac, const Duration(minutes: 2));
    mac.history.record(mac.local('mine'), start.add(const Duration(seconds: 1)));
    phone.history.record(online('two'), start.add(const Duration(seconds: 2)));
    await sync();
    await sync();
    expect(mac.history.length, 3);
    expect(phone.history.length, 3);
    final recap = phone.history.recap(start.year)!;
    expect({for (final s in recap.topSongs) s.track.title}, {'one', 'two', 'mine'});
    // Your file is the phone's own copy, not the Mac's path.
    expect(recap.topSongs.map((s) => s.track).singleWhere((t) => t.isLocal).path, phone.local('mine').path);

    // Cleared here: it does not come back, and the other device keeps its own.
    phone.history.clear();
    await sync();
    expect(phone.history.length, 0);
    expect(mac.history.length, 3);

    // Switched off: nothing is taken or given.
    phone.records = false;
    mac.history.record(online('three'));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    phone.history.record(online('four'));
    await sync();
    expect(phone.history.length, 1);
    expect(mac.history.length, 4);
  });

  test('the links known for your files travel to your other device', () async {
    final mac = await _Device.open('links-mac'), phone = await _Device.open('links-phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    await mac.song('Mine');
    final id = mac.local('Mine').id;
    mac.user.noteUpload(id, 'https://files.catbox.moe/abc.mp3', expires: null, size: 13);
    mac.user.noteOwnLink(id, 'https://example.com/page');
    mac.user.noteOwnCopy(id, online('one'));
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    for (var round = 0; round < 2; round++) {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow(force: true);
      for (final d in [mac, phone]) {
        final here = d.local('Mine').id;
        expect(d.user.uploadLink(here), 'https://files.catbox.moe/abc.mp3');
        expect(d.user.ownLink(here), 'https://example.com/page');
        expect(d.user.onlineCopy(d.local('Mine'))?.id, 'saavn:one');
      }
    }
    Future<void> expectOn(_Device from, String link) async {
      for (var round = 0; round < 2; round++) {
        while (phone.sync.busy || mac.sync.busy) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await from.sync.syncNow(force: true);
      }
      for (final d in [mac, phone]) {
        expect(d.user.uploadLink(d.local('Mine').id), link);
      }
    }

    // Uploaded again, on either device: the newest link is the one.
    const item = 'https://archive.org/download/mine/Mine.mp3';
    mac.user.noteUpload(id, item, expires: null, size: 13);
    await expectOn(mac, item);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    phone.user.noteUpload(phone.local('Mine').id, 'https://files.catbox.moe/new.mp3', expires: null, size: 13);
    await expectOn(phone, 'https://files.catbox.moe/new.mp3');
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a song only your other device has downloaded is borrowed to play', () async {
    final mac = await _Device.open('lends'), phone = await _Device.open('borrows');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    final song = online('rare');
    final file = File(p.join(mac.root.path, 'rare.mp3'))..writeAsStringSync('the rare song');
    mac.user.like(song);
    mac.user.markDownloaded(song, file.path);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    final into = Directory(p.join(phone.root.path, 'borrowed'));
    final copy = await phone.sync.borrow(song, into);
    expect(copy!.readAsStringSync(), 'the rare song');
    expect(p.isWithin(into.path, copy.path), isTrue);
    expect(await phone.sync.borrow(online('nobody'), into), isNull);
    expect(phone.user.downloadedPath(song), isNull);
    // No longer wanted: nothing is fetched.
    final unwanted = Directory(p.join(phone.root.path, 'unwanted'));
    expect(await phone.sync.borrow(song, unwanted, cancelled: () => true), isNull);
    expect(unwanted.existsSync(), isFalse);
    // Asked for twice at once, it is one transfer and both get the file.
    final twice = Directory(p.join(phone.root.path, 'twice'));
    final both = await Future.wait([phone.sync.borrow(song, twice), phone.sync.borrow(song, twice)]);
    expect([for (final f in both) f!.readAsStringSync()], ['the rare song', 'the rare song']);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a failed download comes from the device that has the song', () async {
    final mac = await _Device.open('has'), phone = await _Device.open('lacks');
    final song = online('hard');
    final file = File(p.join(mac.root.path, 'hard.mp3'))..writeAsStringSync('the whole song');
    mac.user.like(song);
    mac.user.markDownloaded(song, file.path);
    phone.user.like(song);
    phone.downloads.jobs[song.id] = DownloadJob(song)..error = 'No luck';

    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    for (var i = 0; i < 200 && phone.user.downloadedPath(song) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final copy = phone.user.downloadedPath(song)!;
    expect(File(copy).readAsStringSync(), 'the whole song');
    expect(phone.downloads.failed, isEmpty);
    for (final d in [mac, phone]) {
      await d.sync.stop();
      await d.user.flush();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a download takes the paired device’s copy and stays the song from its own source', () async {
    final mac = await _Device.open('has'), phone = await _Device.open('wants');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    final song = online('shared');
    final file = File(p.join(mac.root.path, 'shared.aac'))..writeAsStringSync('the whole song');
    mac.user.like(song);
    mac.user.markDownloaded(song, file.path);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    while (phone.sync.busy || mac.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await phone.sync.syncNow(force: true);
    phone.downloads.fromPaired = (track, staging, cancelled, flacOnly) =>
        phone.sync.borrow(track, staging, cancelled: cancelled, reachableOnly: true, flacOnly: flacOnly);

    await phone.downloads.download(song, p.join(phone.root.path, 'Downloads'));

    final copy = phone.user.downloadedPath(song)!;
    expect(File(copy).readAsStringSync(), 'the whole song');
    expect(p.basename(copy), 'x - shared.aac');
    final kept = phone.user.stored(song.id)!;
    expect((kept.origin, kept.uri), (song.origin, song.uri));
    expect(phone.library.tracks.where((t) => t.isLocal), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a song one device can’t get is fetched by the other', () async {
    final web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => web.close(force: true));
    web.listen((request) async {
      request.response.write('the whole song');
      await request.response.close();
    });
    final mac = await _Device.open('can'), phone = await _Device.open('cannot');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    final song = Track(id: 'link:hard', title: 'hard', artist: 'x', origin: TrackOrigin.link, uri: 'http://127.0.0.1:${web.port}/hard.mp3');
    phone.user.like(song);
    phone.downloads.jobs[song.id] = DownloadJob(song)..error = 'No luck';

    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    for (var i = 0; i < 200 && phone.user.downloadedPath(song) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    expect(File(phone.user.downloadedPath(song)!).readAsStringSync(), 'the whole song');
    expect(phone.downloads.failed, isEmpty);
    // It only passed the song on.
    expect(mac.user.downloadedPaths, isEmpty);
    expect(mac.downloads.jobs, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 50)));

  Future<HttpServer> songSite() async {
    final web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => web.close(force: true));
    web.listen((request) async {
      request.response.write('the whole song');
      await request.response.close();
    });
    return web;
  }

  Track linked(HttpServer web) =>
      Track(id: 'link:hard', title: 'hard', artist: 'x', origin: TrackOrigin.link, uri: 'http://127.0.0.1:${web.port}/hard.aac');

  Future<void> stopAll(List<_Device> all) async {
    for (final d in all) {
      await d.sync.stop();
      await d.user.flush();
    }
  }

  Future<void> join(_Device from, _Device to) async {
    expect(await to.sync.showCode(), isNull);
    expect(await from.sync.pair(to.sync.code!), isNull);
    while (from.sync.busy || to.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Rounds as the timer runs them, unforced, until [done].
  Future<void> rounds(_Device d, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await d.sync.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  void fail(_Device d, Track song) {
    d.user.like(song);
    d.downloads.jobs[song.id] = DownloadJob(song)..error = 'No luck';
  }

  test('a song the other device couldn’t fetch is asked for again later, though nothing else changed', () async {
    final web = await songSite();
    var now = DateTime(2027);
    final mac = await _Device.open('mac'), phone = await _Device.open('phone', now: () => now);
    addTearDown(() => stopAll([mac, phone]));
    mac.downloads.offline = true;
    final song = linked(web);
    fail(phone, song);
    await join(phone, mac);
    // Long enough for it to have asked, failed, and gone quiet.
    for (var i = 0; i < 60; i++) {
      await phone.sync.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(phone.user.downloadedPath(song), isNull);

    mac.downloads.offline = false;
    now = now.add(DeviceSyncService.askAgain + const Duration(minutes: 1));
    await rounds(phone, () => phone.user.downloadedPath(song) != null);
    expect(phone.user.downloadedPath(song), isNotNull);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('one device failing to fetch a song doesn’t keep the next from being asked', () async {
    final web = await songSite();
    final phone = await _Device.open('phone'), cannot = await _Device.open('cannot'), can = await _Device.open('can');
    addTearDown(() => stopAll([phone, cannot, can]));
    cannot.downloads.offline = true;
    final song = linked(web);
    fail(phone, song);
    await join(phone, cannot);
    await join(phone, can);
    await rounds(phone, () => phone.user.downloadedPath(song) != null);
    expect(phone.user.downloadedPath(song), isNotNull);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a remix’s original is recovered as the very recording, and finished like any download', () async {
    final web = await songSite();
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    final song = linked(web);
    // The other device has another cut of it under the same id.
    final other = File(p.join(mac.root.path, 'other.aac'))..writeAsStringSync('another cut');
    mac.user.like(song);
    mac.user.markDownloaded(song, other.path);
    phone.downloads.exactOnly = (_) => true;
    phone.downloads.completeDetails = (t) async => t.copyWith(album: 'Filled in');
    final saved = <Track>[];
    phone.downloads.onDownloaded = (t, path) {
      saved.add(t);
      phone.user.markDownloaded(t, path);
    };
    fail(phone, song);
    await join(phone, mac);
    await rounds(phone, () => phone.user.downloadedPath(song) != null);
    expect(File(phone.user.downloadedPath(song)!).readAsStringSync(), 'the whole song');
    expect(saved.single.album, 'Filled in');
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a clean copy under another id doesn’t stand in for an explicit song', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    Track version(String id, {required bool explicit}) => Track(id: id, title: 'Words', artist: 'x', album: 'Record',
        duration: const Duration(minutes: 3), origin: TrackOrigin.saavn, uri: 'https://example.com/$id', explicit: explicit);
    final clean = version('saavn:clean', explicit: false), wanted = version('saavn:explicit', explicit: true);
    final file = File(p.join(mac.root.path, 'clean.aac'))..writeAsStringSync('clean');
    mac.user.like(clean);
    mac.user.markDownloaded(clean, file.path);
    await join(phone, mac);
    expect(await phone.sync.borrow(wanted, Directory(p.join(phone.root.path, 'borrowed'))), isNull);
    expect(await phone.sync.borrow(version('saavn:clean2', explicit: false), Directory(p.join(phone.root.path, 'borrowed'))), isNotNull);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('Offline Mode stops a fetch that is under way for another device', () async {
    final web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => web.close(force: true));
    final asked = Completer<void>();
    web.listen((request) {
      // Answers, then never finishes.
      request.response
        ..contentLength = 1000
        ..add([1, 2, 3]);
      unawaited(request.response.flush());
      if (!asked.isCompleted) asked.complete();
    });
    final mac = await _Device.open('mac');
    addTearDown(() => stopAll([mac]));
    final fetch = mac.downloads.fetchCopy(linked(web), Directory(p.join(mac.root.path, 'peers')), background: true);
    final stopped = expectLater(fetch, throwsA(anything));
    await asked.future;
    mac.downloads.offline = true;
    await stopped.timeout(const Duration(seconds: 10));
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('the same file under two names is copied once', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    for (final name in ['a', 'b']) {
      File(p.join(mac.music.path, '$name.mp3')).writeAsStringSync('the very same bytes');
    }
    await mac.library.scan([mac.music.path]);
    await join(phone, mac);
    await phone.sync.syncNow(force: true);
    expect(Directory(phone.music.path).listSync(recursive: true).where((e) => e.path.endsWith('.mp3')), hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 50)));

  for (final copy in ['a', 'b']) {
    test('unliking a file holds where it is there twice, $copy liked', () async {
      final mac = await _Device.open('mac'), phone = await _Device.open('phone');
      addTearDown(() => stopAll([mac, phone]));
      for (final name in ['a', 'b']) {
        File(p.join(mac.music.path, '$name.mp3')).writeAsStringSync('the very same bytes');
      }
      await mac.library.scan([mac.music.path]);
      await join(phone, mac);
      await _sync(mac, phone);
      mac.user.like(mac.local(copy));
      await _sync(mac, phone);
      expect(phone.library.liked, hasLength(1));
      phone.user.unlike(phone.library.liked.single);
      await _sync(mac, phone);
      await _sync(mac, phone);
      expect(mac.library.liked, isEmpty);
      expect(phone.library.liked, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 50)));
  }

  test('files added while another device copies don’t mix up what it gets', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    await join(phone, mac);
    for (var i = 10; i < 70; i++) {
      File(p.join(mac.music.path, '$i.mp3')).writeAsStringSync('song number $i ' * 200);
    }
    await mac.library.scan([mac.music.path]);
    Iterable<File> there() => phone.music.listSync(recursive: true).whereType<File>().where((e) => e.path.endsWith('.mp3'));
    final copying = phone.sync.syncNow(force: true);
    while (there().isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    for (var i = 0; i < 10; i++) {
      File(p.join(mac.music.path, '0$i.mp3')).writeAsStringSync('new $i');
    }
    await mac.library.scan([mac.music.path]);
    unawaited(mac.sync.syncNow(force: true));
    await copying;
    expect(there().where((f) => !p.basename(f.path).startsWith('0')), hasLength(60));
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a bare copy of a download, from the old music transfer, does not come back', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    final download = File(p.join(mac.music.path, 'Arion', 'one.mp3'))..createSync(recursive: true);
    download.writeAsStringSync('the very same bytes');
    mac.user.like(online('one'));
    mac.user.markDownloaded(online('one'), download.path);
    await mac.library.scan([mac.music.path]);
    File(p.join(phone.music.path, 'one.mp3')).writeAsStringSync('the very same bytes');
    await phone.library.scan([phone.music.path]);
    await phone.song('own');
    await join(mac, phone);
    await mac.sync.syncNow(force: true);
    expect(mac.user.downloadedPaths, [download.path]);
    expect([for (final e in mac.music.listSync(recursive: true).whereType<File>()) p.basename(e.path)]..sort(), ['one.mp3', 'own.mp3']);
  }, timeout: const Timeout(Duration(seconds: 50)));

  /// Forced rounds both ways, until [done].
  Future<void> settle(_Device d, bool Function() done) async {
    for (var i = 0; i < 40 && !done(); i++) {
      await d.sync.syncNow(force: true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  test('a song added while a playlist’s picture is on its way stays in it', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    final support = Directory.systemTemp.createTempSync('arion_meanwhile');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var asked = 0;
    messenger.setMockMethodCallHandler(paths, (_) async => Directory(p.join(support.path, '${asked++}')).path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      support.deleteSync(recursive: true);
    });
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    final list = mac.user.createPlaylist('Mine', tracks: [online('first')]);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await settle(phone, () => phone.user.playlists.isNotEmpty);
    final there = phone.user.playlists.single;
    await mac.user.setPlaylistCover(list, Uint8List.fromList([1, 2, 3]));
    mac.user.addToPlaylist(list, online('second'));
    var added = false;
    phone.sync.pictureArrives = () {
      if (!added) added = phone.user.addToPlaylist(there, online('meanwhile'));
      return true;
    };
    await settle(phone, () => there.cover != null && list.trackIds.length == 3);
    expect(added, isTrue);
    expect(there.trackIds.toSet(), {'saavn:first', 'saavn:second', 'saavn:meanwhile'});
    expect(list.trackIds.toSet(), there.trackIds.toSet());
  });

  test('what couldn’t be written isn’t agreed on as had', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
      }
    });
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await pumpEventQueue();
    while (phone.sync.busy || mac.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    List<File> bases() => [for (final f in Directory(p.join(phone.root.path, 'data')).listSync()) if (f is File && p.basename(f.path).startsWith('sync_base_')) f];
    final before = bases().map((f) => f.readAsStringSync()).join();
    // A folder where the library goes: it can't be written.
    final library = File(p.join(phone.root.path, 'data', 'library.json'));
    await phone.user.flush();
    if (library.existsSync()) library.deleteSync();
    Directory(library.path).createSync();
    mac.user.like(online('unwritten'));
    await phone.sync.syncNow(force: true);
    expect(bases().map((f) => f.readAsStringSync()).join(), before);
  });

  test('a picture that didn’t arrive isn’t taken for a removal', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    final support = Directory.systemTemp.createTempSync('arion_covers');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var asked = 0;
    // One folder for each device's pictures.
    messenger.setMockMethodCallHandler(paths, (_) async => Directory(p.join(support.path, '${asked++}')).path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      support.deleteSync(recursive: true);
    });
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    final list = mac.user.createPlaylist('Mine');
    await mac.user.setPlaylistCover(list, Uint8List.fromList([1, 2, 3]));
    final picture = File(list.cover!);
    // It can be listed but not handed over, as when the transfer drops.
    var sending = false;
    phone.sync.pictureArrives = () => sending;
    await join(phone, mac);
    for (var i = 0; i < 3; i++) {
      await phone.sync.syncNow(force: true);
      await mac.sync.syncNow(force: true);
    }
    expect(mac.user.playlists.single.cover, picture.path);
    expect(picture.existsSync(), isTrue);
    expect(phone.user.playlists.single.cover, isNull);

    sending = true;
    await settle(phone, () => phone.user.playlists.single.cover != null);
    expect(File(phone.user.playlists.single.cover!).readAsBytesSync(), [1, 2, 3]);
    expect(picture.existsSync(), isTrue);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a long list of failed songs is worked through to the end', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone', mostAsked: 2);
    addTearDown(() => stopAll([mac, phone]));
    mac.downloads.offline = true;
    for (var i = 0; i < 4; i++) {
      fail(phone, online('gone$i'));
    }
    final song = online('there');
    fail(phone, song);
    final file = File(p.join(mac.root.path, 'there.aac'))..writeAsStringSync('the whole song');
    mac.user.like(song);
    mac.user.markDownloaded(song, file.path);
    await join(phone, mac);
    await rounds(phone, () => phone.user.downloadedPath(song) != null);
    expect(phone.user.downloadedPath(song), isNotNull);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a failed song that another copy has since served isn’t fetched again', () async {
    final phone = await _Device.open('phone');
    addTearDown(() => stopAll([phone]));
    final song = online('served');
    fail(phone, song);
    final file = File(p.join(phone.root.path, 'served.aac'))..writeAsStringSync('already here');
    phone.user.markDownloaded(song, file.path);
    expect(phone.downloads.failed, isEmpty);
    var fetched = false;
    await phone.downloads.accept(song, phone.root.path, (_, _) async {
      fetched = true;
      return null;
    });
    expect(fetched, isFalse);
    expect(phone.user.downloadedPath(song), file.path);
  });

  test('another recording under the same name is copied; new tags are not', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    List<int> mp3(String tag, String sound) => [...'ID3'.codeUnits, 3, 0, 0, 0, 0, 0, tag.length, ...tag.codeUnits, 0xff, 0xfb, ...sound.codeUnits];
    final file = File(p.join(mac.music.path, 'song.mp3'))..writeAsBytesSync(mp3('old', 'the first recording'));
    await mac.library.scan([mac.music.path]);
    await join(phone, mac);
    await phone.sync.syncNow(force: true);
    int copies() => Directory(phone.music.path).listSync(recursive: true).where((e) => e.path.endsWith('.mp3')).length;
    expect(copies(), 1);

    // Another size too, so that it is seen at once.
    file.writeAsBytesSync(mp3('new tags!', 'the first recording'));
    await mac.library.scan([mac.music.path]);
    await settle(phone, () => false);
    expect(copies(), 1);

    file.writeAsBytesSync(mp3('new tags!', 'quite another recording'));
    await mac.library.scan([mac.music.path]);
    await settle(phone, () => copies() == 2);
    expect(copies(), 2);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a replaced recording that couldn’t be noted is noticed again after a restart', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    addTearDown(() => stopAll([mac, phone]));
    List<int> mp3(String sound) => [0xff, 0xfb, ...sound.codeUnits];
    final file = File(p.join(mac.music.path, 'song.mp3'))..writeAsBytesSync(mp3('the first recording'));
    await mac.library.scan([mac.music.path]);
    await join(phone, mac);
    await phone.sync.syncNow(force: true);
    final data = p.join(mac.root.path, 'data');
    String saved(String name) => File(p.join(data, name)).readAsStringSync();
    final sounds = saved('device-sync-audio.json');

    // The ids can't be written: what was last known of the sound stays.
    final blocker = Directory(p.join(data, 'device-sync-ids.json.tmp'))..createSync();
    file.writeAsBytesSync(mp3('quite another recording, longer'));
    await mac.library.scan([mac.music.path]);
    int copies() => Directory(phone.music.path).listSync(recursive: true).where((e) => e.path.endsWith('.mp3')).length;
    await settle(phone, () => copies() == 2);
    expect(saved('device-sync-audio.json'), sounds);
    blocker.deleteSync();
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a paired device can offer the same recording under another source ID', () async {
    final mac = await _Device.open('equivalent-source'), phone = await _Device.open('needs-equivalent');
    addTearDown(() async {
      for (final device in [mac, phone]) {
        await device.sync.stop();
        await device.user.flush();
      }
    });
    final wanted = online('wanted').copyWith(
      title: 'Night Drive', album: 'Blue Sky', duration: const Duration(minutes: 3),
    );
    final other = Track(
      id: 'yt:equivalent', title: wanted.title, artist: wanted.artist,
      album: wanted.album, duration: wanted.duration,
      origin: TrackOrigin.youtube, uri: 'https://example.com/other',
    );
    final wrong = online('wrong-version').copyWith(
      title: wanted.title, artist: wanted.artist, album: wanted.album,
      duration: const Duration(minutes: 4),
    );
    for (final track in [wrong, other]) {
      final file = File(p.join(mac.root.path, '${track.origin.name}.mp3'))
        ..writeAsStringSync(track.id);
      mac.user.like(track);
      mac.user.markDownloaded(track, file.path);
    }
    phone.user.like(wanted);
    phone.downloads.jobs[wanted.id] = DownloadJob(wanted)..error = 'No luck';

    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    for (var i = 0; i < 200 && phone.user.downloadedPath(wanted) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(File(phone.user.downloadedPath(wanted)!).readAsStringSync(), other.id);
    expect(phone.downloads.failed, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('two different songs with the same file name both end up on both devices', () async {
    final mac = await _Device.open('same1'), phone = await _Device.open('same2');
    File(p.join(mac.music.path, 'Intro.mp3')).writeAsStringSync('the Mac intro');
    File(p.join(phone.music.path, 'Intro.mp3')).writeAsStringSync('the phone intro');
    await mac.library.scan([mac.music.path]);
    await phone.library.scan([phone.music.path]);
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    for (var i = 0; i < 3; i++) {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow(force: true);
      await phone.library.scan([phone.music.path]);
      await mac.library.scan([mac.music.path]);
    }
    for (final d in [mac, phone]) {
      final contents = [
        for (final f in d.music.listSync(recursive: true).whereType<File>()) f.readAsStringSync(),
      ]..sort();
      expect(contents, ['the Mac intro', 'the phone intro'], reason: d.music.path);
    }
    for (final d in [mac, phone]) {
      await d.sync.stop();
      await d.user.flush();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a song far down a long list of failed downloads is still found', () async {
    final mac = await _Device.open('has2'), phone = await _Device.open('lacks2');
    final song = online('last');
    final file = File(p.join(mac.root.path, 'last.mp3'))..writeAsStringSync('the last song');
    mac.user.like(song);
    mac.user.markDownloaded(song, file.path);
    for (var i = 0; i < 205; i++) {
      final t = online('f$i');
      phone.downloads.jobs[t.id] = DownloadJob(t)..error = 'No luck';
    }
    phone.user.like(song);
    phone.downloads.jobs[song.id] = DownloadJob(song)..error = 'No luck';
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    for (var i = 0; i < 200 && phone.user.downloadedPath(song) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(File(phone.user.downloadedPath(song)!).readAsStringSync(), 'the last song');
    for (final d in [mac, phone]) {
      await d.sync.stop();
      await d.user.flush();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a device that lost its library does not empty the other one', () async {
    final mac = await _Device.open('whole'), phone = await _Device.open('reset');
    for (var i = 0; i < 24; i++) {
      mac.user.like(online('s$i'));
    }
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    while (phone.sync.busy || mac.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await phone.sync.syncNow(force: true);
    expect(phone.library.liked, hasLength(24));
    // The phone's library file is lost; it starts the next sync.
    for (final t in [...phone.library.liked]) {
      phone.user.unlike(t);
    }
    await phone.sync.syncNow(force: true);
    expect(mac.library.liked, hasLength(24));
    expect(phone.library.liked, hasLength(24));
    for (final d in [mac, phone]) {
      await d.sync.stop();
      await d.user.flush();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('nor does one that still has its podcasts', () async {
    final mac = await _Device.open('whole'), phone = await _Device.open('reset');
    addTearDown(() async {
      for (final d in [mac, phone]) {
        await d.sync.stop();
        await d.user.flush();
      }
    });
    for (var i = 0; i < 24; i++) {
      mac.user.like(online('s$i'));
    }
    mac.podcasts.follow(PodcastShow(feedUrl: 'https://example.com/tides.xml', title: 'Tides'));
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    await _sync(mac, phone);
    expect((phone.library.liked.length, phone.podcasts.shows.length), (24, 1));
    for (final t in [...phone.library.liked]) {
      phone.user.unlike(t);
    }
    await _sync(mac, phone);
    expect((mac.library.liked.length, phone.library.liked.length), (24, 24));
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('a device is not paired with itself by its own code', () async {
    final mac = await _Device.open('alone');
    expect(await mac.sync.showCode(), isNull);
    final code = mac.sync.code!;
    expect(await mac.sync.pair(code), isNotNull);
    expect(mac.sync.devices, isEmpty);
    expect(mac.sync.code, code); // still there for the other device
    await mac.sync.stop();
  });

  test('two devices syncing at once can both sync again', () async {
    final a = await _Device.open('one'), b = await _Device.open('two');
    expect(await a.sync.showCode(), isNull);
    expect(await b.sync.pair(a.sync.code!), isNull);
    Future<void> idle() async {
      for (var i = 0; i < 250 && (a.sync.busy || b.sync.busy); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect([a.sync.busy, b.sync.busy], [false, false]);
    }

    await idle();
    // The one with the higher id answers the other in the middle of its own
    // round, and that answer takes longer than the round.
    final (low, high) = a.sync.id.compareTo(b.sync.id) < 0 ? (a, b) : (b, a);
    low.player.session = {'at': 1000, 'order': [online('x').toJson()], 'index': 0, 'positionMs': 1};
    late Future<void> own;
    var overlapped = false;
    high.player.adopting = () async {
      await own;
      overlapped = true;
    };
    own = high.sync.syncNow(force: true);
    await Future.wait([own, low.sync.syncNow(force: true)]);
    await idle();
    expect(overlapped, isTrue);
    for (final d in [low, high]) {
      await d.sync.stop();
      await d.user.flush();
    }
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('what paired devices send each other cannot be read on the way', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    await mac.song('Mine');
    mac.user.like(online('very-private-song'));
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);

    // Someone in the middle, passing everything on and keeping a copy.
    final heard = BytesBuilder();
    final tap = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final real = phone.sync.devices.single.port;
    tap.listen((from) async {
      final to = await Socket.connect(InternetAddress.loopbackIPv4, real);
      from.listen((b) {
        heard.add(b);
        to.add(b);
      }, onDone: to.destroy, onError: (_) {});
      to.listen((b) {
        heard.add(b);
        from.add(b);
      }, onDone: from.destroy, onError: (_) {});
    });
    while (phone.sync.busy || mac.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    phone.sync.devices.single.port = tap.port;
    await phone.sync.syncNow(force: true);

    expect(phone.liked, contains('very-private-song'));
    expect(File(p.join(phone.music.path, 'Music', 'Mine.mp3')).existsSync() || phone.library.tracks.any((t) => t.path?.endsWith('Mine.mp3') ?? false), isTrue);
    final wire = String.fromCharCodes(heard.takeBytes());
    expect(wire, contains('/sync'));
    for (final secret in ['very-private-song', 'audio of Mine', 'Mine.mp3']) {
      expect(wire, isNot(contains(secret)), reason: secret);
    }
    await tap.close();
    await mac.sync.stop();
    await phone.sync.stop();
  });

  test('an Arion from before the encryption gets nothing and is named as such', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    final peer = phone.sync.devices.single;
    while (phone.sync.busy || mac.sync.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    // It asks the way the old one did: signed, but in the clear.
    const nonce = 'abc';
    final key = utf8.encode(peer.key);
    final signature = Hmac(sha256, key).convert(utf8.encode('GET\n/ping\n$nonce\n${sha256.convert(const [])}')).toString();
    final http = HttpClient();
    final request = await http.getUrl(Uri.parse('http://127.0.0.1:${peer.port}/ping'));
    request.headers
      ..set('x-arion-id', phone.sync.id)
      ..set('x-arion-nonce', nonce)
      ..set('x-arion-sig', signature);
    final response = await request.close();
    expect(response.statusCode, HttpStatus.upgradeRequired);
    expect(mac.sync.devices.single.outdated, isTrue);
    http.close(force: true);

    // And answers that way: nothing of it is taken.
    final old = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    old.listen((r) => r.response
      ..write('{"stamp":"x"}')
      ..close());
    peer.port = old.port;
    await phone.sync.syncNow(force: true);
    expect(peer.outdated, isTrue);
    expect(peer.syncedAt == null || !peer.reachable, isTrue);
    await old.close(force: true);
    await mac.sync.stop();
    await phone.sync.stop();
  });

  test('a paired device can be used as a remote, and take over playing', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    await mac.song('Mine');
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    final remote = phone.sync.devices.single;

    expect((await phone.sync.remoteState(remote))!.title, isNull);
    mac.player.now = {'title': 'Song', 'artist': 'Someone', 'playing': true, 'positionMs': 1000, 'durationMs': 60000, 'volume': 40};
    final state = (await phone.sync.remoteState(remote))!;
    expect((state.title, state.playing, state.volume), ('Song', true, 40));

    expect(await phone.sync.control(remote, 'pause'), isTrue);
    expect(await phone.sync.control(remote, 'seek', 5000), isTrue);
    expect(await phone.sync.control(remote, 'format disk'), isFalse);
    expect(mac.player.pressed, [('pause', null), ('seek', 5000)]);

    // What plays here goes there, and comes back.
    phone.player.session = {'at': 1, 'order': [online('two').toJson()], 'index': 0, 'positionMs': 7000};
    expect(await phone.sync.playThere(remote), isNull);
    expect(mac.player.taken!['positionMs'], 7000);
    expect(phone.player.pressed.last, ('pause', null));
    expect(phone.sync.playingElsewhere?.name, 'mac', reason: 'known without waiting for the next sync');
    mac.player.session = {'at': 1, 'order': [online('three').toJson()], 'index': 0, 'positionMs': 9000};
    expect(await phone.sync.playHere(remote), isNull);
    expect((phone.player.taken!['order'] as List).single['id'], 'saavn:three');
    expect(mac.player.pressed.last, ('pause', null));
    expect(phone.sync.playingElsewhere, isNull);

    // A device that can't take it keeps playing where it was.
    phone.player.takes = false;
    final before = mac.player.pressed.length;
    expect(await phone.sync.playHere(remote), isNotNull);
    expect(mac.player.pressed.length, before);
    await mac.sync.stop();
    await phone.sync.stop();
    expect(await phone.sync.playHere(remote), isNotNull);
  });

  test('a sync also tells whether music is on at the other device', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Future<String?> after() async {
      while (phone.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return phone.sync.playingElsewhere?.name;
    }

    expect(await after(), isNull);
    mac.player.now = {'title': 'Song', 'playing': true};
    expect(await after(), 'mac');
    mac.player.now = {'title': 'Song', 'playing': false};
    expect(await after(), isNull);
    // Its own music goes first, and what was heard before is forgotten.
    mac.player.now = {'title': 'Song', 'playing': true};
    expect(await after(), 'mac');
    phone.player.playing = true;
    expect(await after(), isNull);
    phone.player.playing = false;
    expect(await after(), 'mac');
    await mac.sync.stop();
    expect(await after(), isNull);
    await phone.sync.stop();
  });

  test('a stranger on the network is refused', () async {
    final mac = await _Device.open('mac');
    expect(await mac.sync.showCode(), isNull);
    final code = mac.sync.code!;
    final other = await _Device.open('other');
    await other.sync.pair(code);
    mac.sync.devices.clear();
    mac.user.like(online('secret'));
    await other.sync.syncNow(force: true);
    expect(other.liked, isEmpty);
    await mac.sync.stop();
    await other.sync.stop();
  });

  test('a pause or a seek is a reason to sync again, a song just playing on is not', () async {
    final mac = await _Device.open('mac'), phone = await _Device.open('phone');
    await mac.song('Mine');
    await phone.song('Yours');
    expect(await mac.sync.showCode(), isNull);
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Map<String, dynamic> session(int ms) => {'at': 1000, 'order': [mac.local('Mine').toJson()], 'index': 0, 'positionMs': ms};
    Future<void> idle() async {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    phone.player.session = session(5000);
    await idle();
    await phone.sync.syncNow(force: true);
    final first = phone.sync.devices.single.syncedAt;
    expect(first, isNotNull);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    await phone.sync.syncNow();
    expect(phone.sync.devices.single.syncedAt, first, reason: 'nothing changed');

    // Playing on: the clock alone changes nothing that matters.
    phone.player.playing = true;
    await phone.sync.syncNow();
    final playingSince = phone.sync.devices.single.syncedAt;
    phone.player.session = session(65000);
    await phone.sync.syncNow();
    expect(phone.sync.devices.single.syncedAt, playingSince);

    // Pausing or seeking while paused is.
    phone.player.playing = false;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await phone.sync.syncNow();
    final paused = phone.sync.devices.single.syncedAt;
    expect(paused!.isAfter(playingSince ?? first!), isTrue);
    phone.player.session = session(90000);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await phone.sync.syncNow();
    expect(phone.sync.devices.single.syncedAt!.isAfter(paused), isTrue);
  });

  test('an old offer is never answered with another file, however many were offered since', () {
    final book = OfferBook(capacity: 100);
    final first = book.add('/music/first.mp3');
    for (var i = 0; i < 250; i++) {
      book.add('/music/$i.mp3');
    }
    final newest = book.add('/music/last.mp3');
    expect(book.pathOf(first), isNull);
    expect(book.pathOf(newest), '/music/last.mp3');
    final numbers = <int>{first, newest};
    expect(numbers.length, 2);
    for (var n = 0; n <= newest; n++) {
      final path = book.pathOf(n);
      if (path != null) expect(path, n == newest ? '/music/last.mp3' : '/music/${n - 1}.mp3');
    }
  });
}
