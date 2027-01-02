import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/archive_account.dart';
import 'package:arion/services/device_sync.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/login_sync.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/jam.dart' show LocalAddress;
import 'package:arion/sources/podcasts.dart' show PodcastShow;
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// PHP's own web server with the files from server/sync.
class _Server {
  late final Directory dir;
  late Process _process;
  late final int port;
  String get address => 'http://127.0.0.1:$port/';
  Directory get boxes => Directory('${dir.path}/data/boxes');
  static const password = 'a long password';

  static Future<_Server> open({int? room}) async {
    final s = _Server()..dir = Directory.systemTemp.createTempSync('arion_php');
    File('server/sync/index.php').copySync('${s.dir.path}/index.php');
    File('${s.dir.path}/config.php').writeAsStringSync("<?php return ['password' => '$password'${room == null ? '' : ", 'room' => $room"}];");
    final free = await ServerSocket.bind('127.0.0.1', 0);
    s.port = free.port;
    await free.close();
    await s.start();
    addTearDown(() async {
      await s.stop();
      s.dir.deleteSync(recursive: true);
    });
    return s;
  }

  Future<void> start() async {
    _process = await Process.start('php', ['-S', '127.0.0.1:$port', '-t', dir.path]);
    _process.stdout.drain<void>();
    _process.stderr.drain<void>();
    for (var i = 0; i < 100; i++) {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  Future<void> stop() async {
    _process.kill(ProcessSignal.sigint);
    await _process.exitCode;
  }

  String invite([String label = 'Ann']) {
    const code = 'ABCDEFGH23456789';
    final n = (_made++).toString().padLeft(2, '2').replaceAll(RegExp('[01]'), 'Z');
    final full = code.substring(2) + n;
    Directory('${dir.path}/data').createSync();
    final file = File('${dir.path}/data/invites.json');
    final all = file.existsSync() ? jsonDecode(file.readAsStringSync()) as Map : {};
    all['${sha256.convert(utf8.encode(full))}'] = {'label': label, 'made': 1};
    file.writeAsStringSync(jsonEncode(all));
    return full.toLowerCase();
  }

  int _made = 20;
}

class _Player implements SyncPlayer {
  Map<String, dynamic>? session;
  @override
  bool playing = false, jamOn = false;
  @override
  int playRequests = 0;
  @override
  Map<String, dynamic>? sessionSnapshot() => session;
  @override
  Future<void> adoptSession(Map<String, dynamic> s) async => session = s;
  @override
  Map<String, dynamic>? nowPlaying() => null;
  @override
  Future<bool> remote(String action, num? value, {String? only}) async => false;
  @override
  Future<bool?> takeSession(Map<String, dynamic> session, {int? since}) async => false;
}

/// Counts what goes to the server, and can lose it.
class _Client extends http.BaseClient {
  final _inner = http.Client();
  final asked = <String>[];
  bool down = false;

  /// What is done there without the answer arriving.
  String? lost;
  Future<void> Function(String action)? before;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final action = request.url.queryParameters['do']!;
    asked.add(action);
    if (down) throw http.ClientException('down');
    await before?.call(action);
    final answer = await _inner.send(request);
    if (action == lost) {
      lost = null;
      throw http.ClientException('lost');
    }
    return answer;
  }
}

class _Device {
  late final Directory root, music, data;
  late final UserLibrary user;
  late final LibraryService library;
  late final SettingsService settings;
  late final ListeningHistory history;
  late DeviceSyncService sync;
  final player = _Player();
  final client = _Client();
  late final String name;
  late final PodcastLibrary podcasts;
  late final LoginSync logins;
  ServerSync get server => sync.server;

  static Future<_Device> open(String name) async {
    final d = _Device()..name = name;
    d.root = Directory.systemTemp.createTempSync('arion_server_$name');
    d.music = Directory(p.join(d.root.path, 'Music'))..createSync();
    d.data = Directory(p.join(d.root.path, 'data'))..createSync();
    d.user = await UserLibrary.load(directory: d.data);
    d.library = LibraryService(d.user, artworkDirectory: Directory(p.join(d.data.path, 'covers')));
    SharedPreferences.setMockInitialValues({});
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    d.settings = SettingsService(prefs);
    d.logins = LoginSync(d.settings, ArchiveAccount(prefs));
    d.podcasts = await PodcastLibrary.load(d.data);
    d.history = await ListeningHistory.load(File(p.join(d.data.path, 'history.json')));
    await d.library.scan([d.music.path]);
    await d.start();
    addTearDown(() async {
      await d.sync.stop();
      await d.user.flushed();
      await d.history.flush();
      d.root.deleteSync(recursive: true);
    });
    return d;
  }

  Future<void> start() async {
    sync = DeviceSyncService(
      directory: data,
      user: user,
      library: library,
      podcasts: podcasts,
      settings: settings,
      logins: logins,
      player: player,
      history: history,
      folders: () => [music.path],
      incoming: () => p.join(music.path, 'Synced'),
      deviceName: name,
      bindAddress: InternetAddress.loopbackIPv4,
      discovery: false,
      findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])],
      candidates: () async => [],
      serverClient: client,
    );
    await sync.start();
    // No upload is there unless a test says so.
    sync.uploads.client = MockClient((_) async => http.Response('', 404));
  }

  /// One look at the server, begun after what was changed until now.
  Future<void> look() async {
    while (server.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await server.sync(force: true);
  }

  Future<void> join(_Server at, String invite) async {
    expect(await server.connect(at.address, invite), isNull);
    await look();
    expect(server.problem, isNull);
  }

  Future<void> joinLike(_Device other) async {
    expect(await server.recover('${other.server.box!.address}', other.server.box!.recoveryCode), isNull);
    await look();
    expect(server.problem, isNull);
  }

  List<String> get liked => [for (final t in library.liked) t.title]..sort();
  void like(String id) => user.like(online(id));
  void unlike(String id) => user.unlike(online(id));
}

Track online(String id) => Track(id: 'saavn:$id', title: id, artist: 'x', origin: TrackOrigin.saavn, uri: 'https://example.com/$id');

void main() {
  final bool hasPhp = () {
    try {
      return Process.runSync('php', ['-v']).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }();
  // On GitHub it has to be there.
  final Object skip = hasPhp || Platform.environment.containsKey('CI') ? false : 'needs PHP';

  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding would answer every request itself.
  HttpOverrides.global = null;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.createTempSync('arion_server_covers').path);

  test('addresses and recovery codes', () {
    String? read(String s) => ServerBox.readAddress(s)?.toString();
    expect(read('music.example.com/arion'), 'https://music.example.com/arion/');
    expect(read(' https://example.com/sync/index.php?x=1#y '), 'https://example.com/sync/index.php');
    expect(read('192.168.1.5:8080'), 'http://192.168.1.5:8080/');
    expect(read('http://nas.local/arion'), 'http://nas.local/arion/');
    expect(read('http://example.com'), isNull, reason: 'would send the key in the clear');
    expect(read('http://172.32.0.1'), isNull);
    expect(read('two words'), isNull);
    expect(read('ftp://example.com'), isNull);
    for (final secret in ['00000000000000000000000000000000', 'ffffffffffffffffffffffffffffffff', '0123456789abcdef0123456789abcdef']) {
      final code = ServerBox(Uri.parse('https://example.com/'), secret).recoveryCode;
      expect(ServerBox.readRecoveryCode(code.toLowerCase().replaceAll('0', 'o').replaceAll('-', ' ')), secret);
      expect(ServerBox.readRecoveryCode(code.replaceRange(5, 6, code[5] == '7' ? '8' : '7')), isNull);
    }
  });

  group('with the server', skip: skip, () {
  test('two devices that never meet have the same library', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    for (final id in ['a', 'b', 'c']) {
      mac.like(id);
    }
    phone.like('d');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    expect(phone.liked, ['a', 'b', 'c', 'd']);
    await mac.look();
    expect(mac.liked, ['a', 'b', 'c', 'd']);
    // Each changes something while the other is off.
    mac
      ..unlike('a')
      ..like('e');
    phone.unlike('b');
    final list = phone.user.createPlaylist('Evenings');
    phone.user.addToPlaylist(list, online('c'));
    await mac.look();
    await phone.look();
    await mac.look();
    expect(mac.liked, ['c', 'd', 'e']);
    expect(phone.liked, mac.liked);
    expect(mac.user.playlists.single.name, 'Evenings');
    // Nothing is sent when nothing changed, by either.
    for (final d in [mac, phone, mac, phone]) {
      d.client.asked.clear();
      await d.look();
      expect(d.client.asked, ['list'], reason: d.name);
    }
    // After a start it isn't all fetched again either.
    await phone.sync.stop();
    await phone.start();
    await phone.look();
    phone.client.asked.clear();
    await phone.look();
    expect(phone.client.asked, ['list']);
    expect({for (final d in phone.server.devices) d.name}, {'Mac', 'Phone'});
  });

  /// Files of [d]'s own, with what they sound like in place of music.
  Future<List<Track>> files(_Device d, List<String> names) async {
    for (final name in names) {
      File(p.join(d.music.path, '$name.mp3')).writeAsStringSync('the sound of $name');
    }
    await d.library.scan([d.music.path]);
    return [for (final name in names) d.library.tracks.firstWhere((t) => t.title == name)];
  }

  test('a file that stays on the other device plays from any link it has', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final [copy, kept, soon, gone, page, both, bare] = await files(mac, ['copy', 'kept', 'soon', 'gone', 'page', 'both', 'bare']);
    final user = mac.user;
    // The song it is online, an upload that stays, one that runs out, one that
    // has, and a page link alone, as Arion used to keep it.
    user.noteOwnCopy(copy.id, online('copy'));
    user.noteUpload(kept.id, 'https://archive.org/download/mine/kept.mp3', expires: null, size: 17);
    user.noteUpload(soon.id, 'https://litterbox.catbox.moe/soon.mp3'.replaceFirst('litterbox', 'litter'), expires: DateTime.now().add(const Duration(hours: 1)), size: 17, hours: 1);
    user.noteUpload(gone.id, 'https://litter.catbox.moe/gone.mp3', expires: DateTime.now().subtract(const Duration(hours: 1)), size: 17, hours: 1);
    user.noteOwnLink(page.id, 'https://example.com/page');
    user.noteUpload(both.id, 'https://files.catbox.moe/both.mp3', expires: null, size: 17);
    user.noteOwnLink(both.id, 'https://example.com/both');
    user.noteOwnCopy(both.id, online('both'));
    for (final t in [copy, kept, soon, gone, page, both, bare]) {
      user.like(t);
    }
    final list = user.createPlaylist('Evenings');
    user.addToPlaylist(list, online('first'));
    user.addToPlaylist(list, kept);
    user.addToPlaylist(list, online('last'));
    user.setCover(kept.id, Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)))).ignore();
    await mac.join(at, at.invite());

    final asked = <String>[];
    phone.sync.songAtLink = (link) async {
      asked.add(link);
      return online('page');
    };
    await phone.joinLike(mac);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await phone.look();
    expect(asked, ['https://example.com/page']);
    expect(phone.liked, ['both', 'copy', 'kept', 'page', 'soon']);
    String uri(String title) => phone.library.liked.firstWhere((t) => t.title == title).uri!;
    expect(uri('copy'), 'https://example.com/copy');
    expect(uri('both'), 'https://example.com/both');
    expect(uri('kept'), 'https://archive.org/download/mine/kept.mp3');
    expect(uri('soon'), 'https://litter.catbox.moe/soon.mp3');
    final there = phone.user.playlists.single;
    expect([for (final id in there.trackIds) phone.user.stored(id)!.title], ['first', 'kept', 'last']);
    // The other device sees nothing of it, and neither keeps sending.
    await mac.look();
    expect(mac.liked, ['bare', 'both', 'copy', 'gone', 'kept', 'page', 'soon']);
    expect([for (final t in mac.library.liked) t.isLocal], everyElement(isTrue));
    expect(mac.user.playlists.single.trackIds, [online('first').id, kept.id, online('last').id]);
    await phone.look();
    for (final d in [mac, phone, mac, phone]) {
      d.client.asked.clear();
      await d.look();
      expect(d.client.asked, ['list'], reason: d.name);
    }

    // Unliked and listed on the phone, also after a start.
    await phone.user.flushed();
    phone.user.unlike(online('copy'));
    phone.user.addToPlaylist(there, online('both'));
    await phone.sync.stop();
    await phone.start();
    phone.history.record(phone.library.liked.firstWhere((t) => t.title == 'kept'));
    await phone.look();
    await mac.look();
    expect(mac.liked, ['bare', 'both', 'gone', 'kept', 'page', 'soon']);
    expect(mac.user.playlists.single.trackIds, [online('first').id, kept.id, online('last').id, both.id]);
    expect([for (final play in mac.history.toSync((id) => id)['plays'] as List) (play as List).first], [kept.id]);

    // Uploaded again, the new link takes over.
    final renewed = <String>[];
    phone.sync.onArrived = (id, next) => renewed.add('$id > ${next.id}');
    mac.user.noteUpload(kept.id, 'https://archive.org/download/mine/again.mp3', expires: null, size: 17);
    await mac.look();
    await phone.look();
    expect(uri('kept'), 'https://archive.org/download/mine/again.mp3');
    expect(there.trackIds, hasLength(4));
    // The player, the history and the chosen lyrics are told.
    expect(renewed, ['link:https://archive.org/download/mine/kept.mp3 > link:https://archive.org/download/mine/again.mp3']);

    // The files come: they take the place of what stood in for them.
    final moved = <String>[];
    phone.sync.onArrived = (id, file) => moved.add(id);
    await files(phone, ['kept', 'both', 'bare']);
    await phone.look();
    expect(moved, unorderedEquals(['link:https://archive.org/download/mine/again.mp3', 'saavn:both']));
    expect(phone.liked, ['bare', 'both', 'kept', 'page', 'soon']);
    expect([for (final t in phone.library.liked) if (t.isLocal) t.title], unorderedEquals(['bare', 'both', 'kept']));
    expect([for (final id in there.trackIds) phone.user.stored(id)!.isLocal], [false, true, false, true]);
    await mac.look();
    expect(mac.liked, ['bare', 'both', 'gone', 'kept', 'page', 'soon']);
    expect(mac.user.playlists.single.trackIds, [online('first').id, kept.id, online('last').id, both.id]);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('your own upload is fetched and takes the place of what stood in for the file', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final [kept, short, copy] = await files(mac, ['kept', 'short', 'copy']);
    final user = mac.user;
    const link = 'https://files.catbox.moe/abc123.mp3';
    // The upload is the file, whatever else is known for it.
    user.noteOwnCopy(kept.id, online('kept'));
    user.noteUpload(kept.id, link, expires: null, size: File(kept.path!).lengthSync());
    // What is at this link isn't what was uploaded.
    user.noteUpload(short.id, 'https://files.catbox.moe/short.mp3', expires: null, size: File(short.path!).lengthSync());
    user.noteOwnCopy(copy.id, online('copy'));
    for (final t in [kept, short, copy]) {
      user.like(t);
    }
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    expect(phone.user.standIns, hasLength(3));

    final asked = <String>[];
    phone.sync.uploads.client = MockClient((request) async {
      asked.add('${request.url}');
      return http.Response(request.url.path == '/abc123.mp3' ? 'the sound of kept' : 'an error page', 200);
    });
    final arrived = <String>[];
    phone.sync.onArrived = (id, file) => arrived.add('$id > ${file.title}');
    phone.settings.offlineMode = true;
    await phone.sync.uploads.run();
    expect(asked, isEmpty);
    phone.settings.offlineMode = false;

    await phone.sync.uploads.run();
    expect(asked, unorderedEquals([link, 'https://files.catbox.moe/short.mp3']));
    final synced = Directory(p.join(phone.music.path, 'Synced'));
    final file = synced.listSync().single as File;
    expect(p.basename(file.path), 'x - kept.mp3');
    expect(file.readAsStringSync(), 'the sound of kept');
    expect(arrived, ['saavn:kept > kept']);
    expect(phone.user.standIns, hasLength(2));
    expect([for (final t in phone.library.liked) if (t.isLocal) t.path], [file.path]);

    // The same file to both devices: it stays one like there, and nothing goes back and forth.
    await phone.look();
    await mac.look();
    expect([for (final t in mac.library.liked) t.id], unorderedEquals([kept.id, short.id, copy.id]));

    // The wrong one isn't asked for again right away, and a deleted file stays deleted.
    asked.clear();
    file.deleteSync();
    await phone.library.scan([phone.music.path]);
    await phone.sync.uploads.run();
    expect(asked, isEmpty);
    expect(synced.listSync(), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a song that is in your library itself is not taken for a file', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final [one, two] = await files(mac, ['one', 'two']);
    mac.user.noteOwnCopy(one.id, online('one'));
    mac.user.noteOwnCopy(two.id, online('two'));
    mac.user.like(one);
    mac.user.like(two);
    await mac.join(at, at.invite());
    phone.like('one');
    await phone.joinLike(mac);
    expect(phone.liked, ['one', 'two']);
    expect(phone.user.standIns, {'saavn:two'});
    await mac.look();
    expect(mac.liked, ['one', 'one', 'two']);
    // The song itself is liked on the other device too, later on.
    mac.like('two');
    await mac.look();
    await phone.look();
    await mac.look();
    expect(mac.liked, ['one', 'one', 'two', 'two']);
    expect(phone.liked, ['one', 'two']);
    // Unliked there, only the file is.
    phone.unlike('two');
    await phone.look();
    await mac.look();
    expect([for (final t in mac.library.liked) t.id], unorderedEquals(['saavn:one', one.id, 'saavn:two']));
    for (final d in [phone, mac, phone, mac]) {
      await d.look();
    }
    d(_Device x) => [for (final t in x.library.liked) t.id];
    expect(d(mac), unorderedEquals(['saavn:one', one.id, 'saavn:two']));
    for (final x in [mac, phone]) {
      x.client.asked.clear();
      await x.look();
      expect(x.client.asked, ['list'], reason: x.name);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a remix of a file plays from its link, and two devices agree on links', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone'), pad = await _Device.open('Pad');
    final [one] = await files(mac, ['one']);
    mac.user.noteOwnCopy(one.id, online('mac'));
    mac.user.noteOwnLink(one.id, 'https://example.com/mac');
    final remix = Track(id: 'remix:abcdef', title: 'one fast', artist: 'x', origin: TrackOrigin.remix, remix: Remix(one, const RemixFx(speed: 1.2)));
    mac.user.saveRemix(remix);
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    final there = phone.user.remixes.single;
    expect(phone.user.sourceOf(there).uri, 'https://example.com/mac');
    await phone.look();
    await mac.look();
    expect(mac.user.remixes.single.remix!.source.id, one.id);

    // A third one knew the same file by other links before.
    final [same] = await files(pad, ['one']);
    pad.user.noteOwnCopy(same.id, online('pad'));
    pad.user.noteOwnLink(same.id, 'https://example.com/pad');
    await pad.joinLike(mac);
    for (final x in [mac, pad, mac, pad]) {
      await x.look();
    }
    expect(pad.user.ownLink(same.id), mac.user.ownLink(one.id));
    expect(pad.user.onlineCopy(same)!.id, mac.user.onlineCopy(one)!.id);
    for (final x in [mac, pad]) {
      x.client.asked.clear();
      await x.look();
      expect(x.client.asked, ['list'], reason: x.name);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('the server can read nothing', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac');
    mac.like('Secretsong');
    mac.history.record(online('Secretsong'));
    await mac.join(at, at.invite());
    final files = at.dir.listSync(recursive: true).whereType<File>().where((f) => !f.path.endsWith('.php')).toList();
    expect(files.length, greaterThan(4));
    for (final f in files) {
      final text = latin1.decode(f.readAsBytesSync());
      for (final word in ['Secretsong', 'saavn', 'Mac', mac.server.box!.secret, mac.server.box!.key, mac.server.box!.id]) {
        expect(text.contains(word), isFalse, reason: '$word in ${f.path}');
      }
      expect(f.path.contains(mac.server.box!.id), isFalse);
    }
  });

  test('both save at once and neither is lost', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    for (var i = 0; i < 4; i++) {
      mac.like('mac$i');
      phone.like('phone$i');
      await Future.wait([mac.look(), phone.look()]);
    }
    await mac.look();
    await phone.look();
    expect(mac.liked, hasLength(8));
    expect(phone.liked, mac.liked);
  });

  test('one person’s library stays apart from another’s, and an invite works once', () async {
    final at = await _Server.open();
    final ann = await _Device.open('Ann'), ben = await _Device.open('Ben');
    ann.like('hers');
    ben.like('his');
    final invite = at.invite();
    await ann.join(at, invite);
    expect(await ben.server.connect(at.address, invite), contains('invite code'));
    expect(ben.server.box, isNull);
    await ben.join(at, at.invite('Ben'));
    await ann.look();
    expect(ann.liked, ['hers']);
    expect(ben.liked, ['his']);
    // Knowing where a box is doesn't open it.
    final box = ann.server.box!;
    Future<http.Response> ask(String action, String id, String key) =>
        http.post(box.address.replace(queryParameters: {'do': action}), headers: {'x-arion-box': id, 'x-arion-key': key});
    expect((await ask('list', box.id, ben.server.box!.key)).statusCode, 404);
    expect((await ask('erase', box.id, ben.server.box!.key)).statusCode, 404);
    expect((await ask('list', '../../config.php', box.key)).statusCode, 400);
  });

  test('covers, where you left off, history and logins come along', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final cover = File(p.join(mac.root.path, 'cover.jpg'))..writeAsBytesSync(img.encodeJpg(img.Image(width: 20, height: 20)));
    final list = mac.user.createPlaylist('Evenings');
    await mac.user.setPlaylistCover(list, await cover.readAsBytes());
    final when = DateTime.now().subtract(const Duration(days: 40));
    mac.history
      ..record(online('old'), when)
      ..record(online('new'));
    mac.settings.connectListenBrainz('abc-123', 'me');
    mac.player.session = {
      'order': [online('new').toJson()], 'index': 0, 'original': ['saavn:new'], 'queued': <int>[], 'positionMs': 5000, 'at': 1000,
    };
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    expect(phone.user.playlists.single.cover, isNotNull);
    expect(File(phone.user.playlists.single.cover!).readAsBytesSync(), cover.readAsBytesSync());
    expect(phone.history.length, 2);
    expect(phone.settings.listenBrainzToken, 'abc-123');
    expect(phone.player.session?['positionMs'], 5000);
    // A play sends its own month only, and none is counted twice.
    phone.history.record(online('new'));
    phone.client.asked.clear();
    await phone.look();
    expect(phone.client.asked.where((a) => a == 'put'), hasLength(1));
    await mac.look();
    await phone.look();
    await mac.look();
    expect((mac.history.length, phone.history.length), (3, 3));
    // While a song plays, its seconds passing are no reason to send.
    mac.player
      ..playing = true
      ..session = {...mac.player.session!, 'at': 2000};
    await mac.look();
    mac.player.session = {...mac.player.session!, 'positionMs': 9000, 'at': 3000};
    mac.client.asked.clear();
    await mac.look();
    expect(mac.client.asked, ['list']);
    mac.player.playing = false;
    await mac.look();
    await phone.look();
    expect(phone.player.session?['positionMs'], 9000);
  });

  test('a queue taken over with an online song for a file keeps all its songs; recent plays are found by their link', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final [known, page] = await files(mac, ['known', 'page']);
    mac.user.noteOwnCopy(known.id, online('known'));
    mac.user.noteOwnLink(page.id, 'https://example.com/page');
    mac.user.addRecent(page);
    mac.player.session = {
      'order': [online('a').toJson(), known.toJson(), online('c').toJson()],
      'index': 0,
      'original': [online('a').id, known.id, online('c').id],
      'kept': [known.id],
      'queued': <int>[],
      'positionMs': 0,
      'at': 1000,
    };
    await mac.join(at, at.invite());
    final asked = <String>[];
    phone.sync.songAtLink = (link) async {
      asked.add(link);
      return online('page');
    };
    await phone.joinLike(mac);
    final session = phone.player.session!;
    final ids = [for (final json in session['order'] as List) (json as Map)['id']];
    expect(ids, ['saavn:a', 'saavn:known', 'saavn:c']);
    expect(session['original'], ids);
    expect(session['kept'], ['saavn:known']);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(asked, ['https://example.com/page']);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('history cleared on every device is gone from the server too', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac');
    mac.history.record(online('a'), DateTime.now().subtract(const Duration(minutes: 1)));
    await mac.join(at, at.invite());
    mac.history.clear();
    await mac.look();
    final phone = await _Device.open('Phone');
    await phone.joinLike(mac);
    expect(phone.history.length, 0);
  });

  test('on Wi-Fi as well: nothing twice, and nothing that was removed comes back', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    mac.like('a');
    await mac.join(at, at.invite());
    await mac.sync.showCode();
    expect(await phone.sync.pair(mac.sync.code!), isNull);
    Future<void> wifi() async {
      while (phone.sync.busy || mac.sync.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.sync.syncNow(force: true);
    }

    await wifi();
    // The code was enough: the phone was told of the server.
    await wifi();
    expect(phone.server.box?.secret, mac.server.box!.secret);
    await phone.look();
    await mac.look();
    await phone.look();
    expect(phone.liked, ['a']);
    // A like goes one way, and is taken back before the other way.
    mac.like('b');
    mac.history.record(online('b'));
    await mac.look();
    await wifi();
    await phone.look();
    expect(phone.liked, ['a', 'b']);
    mac.unlike('b');
    await mac.look();
    await wifi();
    await phone.look();
    await wifi();
    await mac.look();
    expect([mac.liked, phone.liked], [['a'], ['a']]);
    expect((mac.history.length, phone.history.length), (1, 1));
    // Files still go over Wi-Fi.
    File(p.join(mac.music.path, 'own.mp3')).writeAsStringSync('audio');
    await mac.library.scan([mac.music.path]);
    await wifi();
    expect(phone.music.listSync(recursive: true).whereType<File>().map((f) => p.basename(f.path)), contains('own.mp3'));
    // The server fails: Wi-Fi does it all again, then the server catches up.
    mac.client.down = phone.client.down = true;
    await mac.look();
    await phone.look();
    expect(mac.server.problem, ServerProblem.unreachable);
    mac
      ..like('c')
      ..unlike('a');
    await wifi();
    await wifi();
    expect(phone.liked, ['c']);
    mac.client.down = phone.client.down = false;
    await mac.look();
    await phone.look();
    await mac.look();
    expect([mac.liked, phone.liked], [['c'], ['c']]);
  });

  test('a removed device is out, and the others go on by themselves', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone'), lost = await _Device.open('Lost');
    mac.like('a');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    await lost.joinLike(mac);
    await mac.look();
    expect(mac.server.devices, hasLength(3));
    final before = mac.server.box!;
    // The phone has something to send, and the lost one saves during it all.
    phone.like('b');
    var once = true;
    mac.client.before = (action) async {
      if (action != 'close' || !once) return;
      once = false;
      lost.like('late');
      await lost.look();
    };
    expect(await mac.server.removeDevice(lost.sync.id), isNull);
    mac.client.before = null;
    expect(mac.server.box!.secret, isNot(before.secret));
    mac.unlike('a');
    await mac.look();
    await phone.look();
    await mac.look();
    expect(phone.server.box!.secret, mac.server.box!.secret);
    expect(phone.liked, ['b', 'late']);
    expect(mac.liked, ['b', 'late']);
    await lost.look();
    expect(lost.server.problem, ServerProblem.removed);
    expect(lost.server.box, isNull);
    expect(lost.liked, ['a', 'late'], reason: 'what it has stays there');
    expect(await lost.server.recover(at.address, before.recoveryCode), contains('out of date'));
    expect({for (final d in mac.server.devices) d.name}, {'Mac', 'Phone'});
  });

  test('the last answer of a removal gets lost', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone'), lost = await _Device.open('Lost');
    mac.like('a');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    await lost.joinLike(mac);
    await mac.look();
    final before = mac.server.box!.secret;
    mac.client.lost = 'close';
    expect(await mac.server.removeDevice(lost.sync.id), isNotNull);
    for (final d in [mac, phone, lost]) {
      await d.look();
    }
    expect(mac.server.problem, isNull);
    expect(mac.server.box!.secret, isNot(before));
    expect(phone.server.box!.secret, mac.server.box!.secret);
    expect(lost.server.problem, ServerProblem.removed);
    // Any other answer that is lost costs nothing either.
    for (final action in ['list', 'put', 'get']) {
      mac.like('after $action');
      mac.client.lost = action;
      await mac.look();
      await mac.look();
      await phone.look();
      expect(phone.liked, mac.liked, reason: action);
    }
    expect(phone.liked, hasLength(4));
  });

  test('two devices remove one each at the same moment', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final one = await _Device.open('One'), two = await _Device.open('Two');
    mac.like('a');
    await mac.join(at, at.invite());
    for (final d in [phone, one, two]) {
      await d.joinLike(mac);
    }
    await mac.look();
    await phone.look();
    // The phone begins its move when the Mac has copied everything and only
    // has to close the old box.
    var once = true;
    Future<String?>? other;
    final begun = Completer<void>();
    phone.client.before = (action) async {
      if (action == 'list' && !begun.isCompleted) begun.complete();
    };
    mac.client.before = (action) async {
      if (action != 'close' || !once) return;
      once = false;
      other = phone.server.removeDevice(two.sync.id);
      await begun.future;
    };
    expect(await mac.server.removeDevice(one.sync.id), isNull);
    expect(await other, isNull);
    mac.client.before = phone.client.before = null;
    for (final d in [mac, phone, mac, one, two]) {
      await d.look();
    }
    expect([mac.server.problem, phone.server.problem], [null, null]);
    expect(phone.server.box!.secret, mac.server.box!.secret);
    expect({for (final d in mac.server.devices) d.name}, {'Mac', 'Phone'});
    expect([one.server.problem, two.server.problem], [ServerProblem.removed, ServerProblem.removed]);
    mac.like('b');
    await mac.look();
    await phone.look();
    expect(phone.liked, ['a', 'b']);
    // No half-filled box is left lying around.
    final open = [for (final d in at.boxes.listSync().whereType<Directory>()) jsonDecode(File('${d.path}/meta.json').readAsStringSync()) as Map]
        .where((m) => m['closed'] == null);
    expect(open, hasLength(1));
  });

  test('a cover used again while it is being tidied away stays', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final cover = img.encodeJpg(img.Image(width: 20, height: 20));
    final list = mac.user.createPlaylist('Evenings');
    await mac.user.setPlaylistCover(list, cover);
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    final box = mac.server.box!;
    final meta = File('${at.boxes.path}/${sha256.convert(utf8.encode(box.id))}/meta.json');
    Map docs() => (jsonDecode(meta.readAsStringSync()) as Map)['docs'] as Map;
    Iterable pictures() => docs().keys.where((k) => '$k'.startsWith('p'));
    expect(pictures(), hasLength(1));
    void age() {
      final j = jsonDecode(meta.readAsStringSync()) as Map;
      for (final MapEntry(:key, :value) in (j['docs'] as Map).entries) {
        if ('$key'.startsWith('p')) (value as Map)['at'] = 1;
      }
      meta.writeAsStringSync(jsonEncode(j));
    }

    // Nobody uses it any more, and the phone is about to delete it when the
    // Mac gives it to another playlist.
    await mac.user.setPlaylistCover(list, null);
    await mac.look();
    age();
    var once = true;
    phone.client.before = (action) async {
      if (action != 'delete' || !once) return;
      once = false;
      await mac.user.setPlaylistCover(mac.user.createPlaylist('Mornings'), cover);
      await mac.look();
    };
    await phone.look();
    expect(once, isFalse);
    expect(pictures(), hasLength(1));
    // The other way round: deleted just before the Mac says it uses it.
    await mac.user.setPlaylistCover(mac.user.playlists.firstWhere((l) => l.name == 'Mornings'), null);
    await mac.look();
    age();
    await mac.user.setPlaylistCover(list, cover);
    once = true;
    phone.client.before = null;
    mac.client.before = (action) async {
      if (action != 'put' || !once) return;
      once = false;
      await phone.look();
    };
    await mac.look();
    mac.client.before = null;
    expect(once, isFalse);
    await mac.look();
    await mac.look();
    expect(pictures(), hasLength(1));
    // And one that is no longer used does go.
    await mac.user.setPlaylistCover(list, null);
    await mac.look();
    age();
    await phone.look();
    expect(pictures(), isEmpty);
    for (final d in [mac, phone]) {
      await d.look();
      d.client.asked.clear();
      await d.look();
      expect(d.client.asked, ['list'], reason: d.name);
    }
  });

  test('a name given elsewhere while this device saves is not put back', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    final list = mac.user.createPlaylist('A');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    phone.user.setPlaylistDetails(phone.user.playlists.single, name: 'B');
    await phone.look();
    mac.like('own');
    var once = true;
    mac.client.before = (action) async {
      if (action != 'put' || !once) return;
      once = false;
      expect(list.name, 'B');
      phone.user.setPlaylistDetails(phone.user.playlists.single, name: 'C');
      await phone.look();
    };
    await mac.look();
    expect(once, isFalse);
    await mac.look();
    await phone.look();
    expect([mac.user.playlists.single.name, phone.user.playlists.single.name], ['C', 'C']);
    expect([mac.liked, phone.liked], [['own'], ['own']]);
  });

  test('what is known about a file is there once the file is', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    File(p.join(mac.music.path, 'own.mp3')).writeAsStringSync('audio');
    await mac.library.scan([mac.music.path]);
    final own = mac.library.files.single;
    mac.user.like(own);
    mac.user.addToPlaylist(mac.user.createPlaylist('Mine'), own);
    mac.history.record(own);
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    await phone.look();
    expect([phone.liked, phone.history.length], [isEmpty, 0]);
    File(p.join(phone.music.path, 'other name.mp3')).writeAsStringSync('audio');
    await phone.library.scan([phone.music.path]);
    await phone.look();
    final here = phone.library.files.single;
    expect(phone.user.isLiked(here), isTrue);
    expect(phone.user.playlists.single.trackIds, [here.id]);
    expect(phone.history.length, 1);
    // And then there is nothing more to do.
    await mac.look();
    await phone.look();
    phone.client.asked.clear();
    await phone.look();
    expect(phone.client.asked, ['list']);
    expect(mac.user.isLiked(own), isTrue);
  });

  test('a login made while another is being sent is sent next', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    await mac.join(at, at.invite());
    mac.settings.connectListenBrainz('first', 'me', at: 1000);
    var puts = 0;
    mac.client.before = (action) async {
      if (action == 'put' && puts++ == 0) mac.settings.connectListenBrainz('second', 'me', at: 2000);
    };
    await mac.look();
    expect(puts, greaterThan(0));
    await mac.look();
    await phone.joinLike(mac);
    expect(phone.settings.listenBrainzToken, 'second');
  });

  test('disconnecting while a round runs takes over nothing more', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    mac.like('a');
    await mac.look();
    final held = Completer<void>(), reached = Completer<void>();
    phone.sync.beforeApply = () async {
      if (!reached.isCompleted) reached.complete();
      await held.future;
    };
    final round = phone.server.sync(force: true);
    await reached.future;
    expect(await phone.server.disconnect(), isNull);
    held.complete();
    await round;
    phone.sync.beforeApply = null;
    expect(phone.liked, isEmpty);
    expect([phone.server.box, phone.server.problem, phone.server.syncedAt, phone.server.devices], [null, null, null, isEmpty]);
    // Joining again starts from nothing, and finds everything.
    await phone.joinLike(mac);
    expect(phone.liked, ['a']);
  });

  test('an invite still works when the answer to it got lost', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac');
    final invite = at.invite();
    mac.client.lost = 'join';
    expect(await mac.server.connect(at.address, invite), isNotNull);
    expect(mac.server.box, isNull);
    // Also after Arion was closed.
    await mac.sync.stop();
    await mac.start();
    await mac.join(at, invite.toUpperCase());
    expect(at.boxes.listSync(), hasLength(1));
    // Used up for anybody else.
    final other = await _Device.open('Other');
    expect(await other.server.connect(at.address, invite), ServerProblem.invite.text);
  });

  test('a podcast followed after a quiet while is sent right away', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    for (final d in [mac, phone, mac, mac]) {
      await d.look();
    }
    mac.podcasts.follow(PodcastShow(feedUrl: 'https://example.com/tides.xml', title: 'Tides'));
    await mac.look();
    await phone.look();
    expect(phone.podcasts.shows.single.title, 'Tides');
  });

  test('a server that lost everything, or went back in time, removes nothing', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    mac.like('a');
    await mac.join(at, at.invite());
    await phone.joinLike(mac);
    final copy = Directory('${at.dir.path}/copy');
    Process.runSync('cp', ['-r', '${at.dir.path}/data', copy.path]);
    mac.like('b');
    phone.like('c');
    await mac.look();
    await phone.look();
    await mac.look();
    Directory('${at.dir.path}/data').deleteSync(recursive: true);
    copy.renameSync('${at.dir.path}/data');
    await mac.look();
    await phone.look();
    await mac.look();
    expect([mac.liked, phone.liked], [['a', 'b', 'c'], ['a', 'b', 'c']]);
    Directory('${at.dir.path}/data').deleteSync(recursive: true);
    await mac.look();
    expect(mac.server.problem, ServerProblem.gone);
    expect(mac.liked, ['a', 'b', 'c']);
  });

  test('disconnecting, erasing and a full server', () async {
    final at = await _Server.open(room: 1);
    final mac = await _Device.open('Mac'), phone = await _Device.open('Phone');
    mac.like('a');
    // A cover that doesn't fit doesn't hold up the rest.
    final random = Random(1);
    final large = Uint8List.fromList([for (var i = 0; i < 1100000; i++) random.nextInt(256)]);
    final list = mac.user.createPlaylist('Evenings');
    await mac.user.setPlaylistCover(list, large);
    expect(await mac.server.connect(at.address, at.invite()), isNull);
    await mac.look();
    expect(mac.server.problem, ServerProblem.full);
    expect(await phone.server.recover(at.address, mac.server.box!.recoveryCode), isNull);
    await phone.look();
    expect(phone.liked, ['a']);
    expect(await phone.server.disconnect(), isNull);
    expect(phone.server.box, isNull);
    expect(phone.liked, ['a']);
    expect(await mac.server.disconnect(erase: true), isNull);
    expect(at.boxes.listSync(), isEmpty);
    expect(mac.liked, ['a']);
  });

  test('Offline mode asks nothing', () async {
    final at = await _Server.open();
    final mac = await _Device.open('Mac');
    await mac.join(at, at.invite());
    mac.settings.offlineMode = true;
    mac.client.asked.clear();
    await mac.look();
    expect(mac.client.asked, isEmpty);
  });

  test('the host’s page makes invites and removes people, with the password only', () async {
    final at = await _Server.open();
    final browser = HttpClient();
    addTearDown(browser.close);
    var cookie = '';
    Future<(int, String)> open([Map<String, String>? form]) async {
      final request = await browser.openUrl(form == null ? 'GET' : 'POST', Uri.parse(at.address));
      request.followRedirects = false;
      if (cookie.isNotEmpty) request.headers.set('cookie', cookie);
      if (form != null) {
        request.headers.set('content-type', 'application/x-www-form-urlencoded');
        request.write(Uri(queryParameters: form).query);
      }
      final answer = await request.close();
      final set = answer.headers['set-cookie']?.last;
      if (set != null) cookie = set.split(';').first;
      return (answer.statusCode, await utf8.decoder.bind(answer).join());
    }

    expect((await open()).$2, contains('Password'));
    expect((await open({'password': 'wrong'})).$2, contains('Wrong password'));
    expect((await open({'do': 'invite', 'label': 'x'})).$2, isNot(contains('invite code')));
    expect((await open({'password': _Server.password})).$1, 303);
    final form = RegExp('name="form" value="([0-9a-f]+)"').firstMatch((await open()).$2)![1]!;
    await open({'do': 'invite', 'label': 'x', 'form': 'forged'});
    expect(File('${at.dir.path}/data/invites.json').existsSync(), isFalse);
    await open({'do': 'invite', 'label': '<b>Ann</b>', 'form': form});
    final page = (await open()).$2;
    expect(page, isNot(contains('<b>Ann</b>')));
    final code = RegExp('<code>([^<]+)</code>').firstMatch(page)![1]!;
    expect((await open()).$2, isNot(contains(code)));
    final mac = await _Device.open('Mac');
    await mac.join(at, code);
    // With no limit of its own in config.php, each person gets 1 GB.
    expect((await open()).$2, contains(' of 1000 MB'));
    final person = RegExp('name="do" value="remove"><input type="hidden" name="id" value="([0-9a-f]+)"').firstMatch((await open()).$2)![1]!;
    await open({'do': 'remove', 'id': person, 'form': form});
    await mac.look();
    expect(mac.server.problem, ServerProblem.gone);
    cookie = '';
    for (var i = 0; i < 10; i++) {
      await open({'password': 'wrong$i'});
    }
    expect((await open({'password': _Server.password})).$2, contains('Too many'));
  });
  });
}
