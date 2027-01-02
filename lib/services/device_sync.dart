import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' show KeyPairType, SimpleKeyPair, SimplePublicKey, X25519;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/external_track.dart';
import '../core/play_queue.dart';
import '../core/request_cancellation.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../sources/resolver.dart' show ResolvedStream;
import '../sources/source.dart' show httpClient;
import 'archive_upload.dart';
import 'audio_digest.dart';
import 'direct_download.dart';
import 'downloads.dart';
import 'file_sync.dart';
import 'listening_history.dart';
import 'local_upload.dart';
import 'login_sync.dart';
import 'pairing.dart';
import 'jam.dart' show decodeJamCode, encodeJamCode, localAddresses, LocalAddress;
import 'library.dart';
import 'podcast_library.dart';
import 'lyrics.dart' show LyricsService;
import 'settings.dart';
import 'sealed.dart';
import 'snapshot_writer.dart';
import 'sync_merge.dart';
import 'track_metadata.dart';
import 'user_library.dart';
import 'wrong_code_guard.dart';

part 'device_sync_server.dart';
part 'device_sync_uploads.dart';

/// Keeps your own devices the same while they are on one Wi-Fi: liked songs,
/// playlists, albums, podcasts, recently played, where you left off, and your
/// music files. Devices are paired once with a code; every later request is
/// signed and encrypted with the key they agreed on then, so nothing else on
/// the network can join in or read along. A paired device can also be used as
/// a remote for another. No account, and a server ([ServerSync]) only if you
/// want one.

/// What sync needs from the player (the real one is [PlayerService]).
abstract interface class SyncPlayer {
  bool get playing;

  /// Whether a Jam is on, which a handoff would pull apart.
  bool get jamOn;

  /// The queue and position, with when you last listened; null when empty.
  Map<String, dynamic>? sessionSnapshot();

  /// Shows another device's queue, paused where it was left.
  Future<void> adoptSession(Map<String, dynamic> session);

  /// What is on now, for a paired device's remote; null when nothing is.
  Map<String, dynamic>? nowPlaying();

  /// Carries out what the remote asked for: play, pause, next, previous,
  /// seek (to [value] milliseconds) or volume (0 to 100). With [only], the
  /// song's [songKey], nothing happens once another song is on; false then.
  Future<bool> remote(String action, num? value, {String? only});

  /// Stops what is on and plays [session] from another device instead. False
  /// when this device is in no position to, null when you picked something else
  /// meanwhile. With [since], also if that was after [playRequests] said that.
  Future<bool?> takeSession(Map<String, dynamic> session, {int? since});

  int get playRequests;
}

/// Tells the song of a queue snapshot apart without naming it (a file's id
/// can hold its path).
String? songKey(Map<String, dynamic>? session) {
  if (session == null) return null;
  final id = ((session['order'] as List)[session['index'] as int] as Map)['id'];
  return playKey('$id', session['play'] as int? ?? 0);
}

/// One playing of a song: its [id] and which [turn] it is.
String playKey(String id, int turn) => sha256.convert(utf8.encode('$id#$turn')).toString();

/// What a paired device is playing.
class RemoteState {
  RemoteState(this.stamp, Map<String, dynamic>? now)
    : title = now?['title'] as String?,
      song = now?['song'] as String?,
      artist = now?['artist'] as String? ?? '',
      onAir = now?['onAir'] as String?,
      playing = now?['playing'] == true,
      position = Duration(milliseconds: now?['positionMs'] as int? ?? 0),
      duration = Duration(milliseconds: now?['durationMs'] as int? ?? 0),
      volume = (now?['volume'] as num?)?.toDouble(),
      shuffle = now?['shuffle'] as int?,
      repeat = now?['repeat'] as int?,
      liked = now?['liked'] as bool?;

  /// Sent back with a command, so a recording of it is useless later.
  final String stamp;

  /// Null when nothing is on.
  final String? title;

  /// Which playing of it this is, to send back with a seek.
  final String? song;
  final String artist;

  /// The song a radio station says is on. An older Arion doesn't pass it on.
  final String? onAir;
  final bool playing;
  final Duration position, duration;

  /// Null where the system sets the volume (phones).
  final double? volume;

  /// Shuffle (1, or 2 for smart), repeat (1 all, 2 one) and the heart. Null
  /// where they don't apply, and from an older Arion.
  final int? shuffle, repeat;
  final bool? liked;
}

/// Where a paired device can have moved to: the others on the local networks
/// this one is on, its own 256 addresses first and then their neighbours, as
/// home routers often hand out four such blocks. Never a mobile or VPN network.
List<String> lanHosts(List<LocalAddress> own) {
  final usable = [
    for (final a in own)
      if ((a.ip[0] == 10 || (a.ip[0] == 172 && a.ip[1] >= 16 && a.ip[1] <= 31) || (a.ip[0] == 192 && a.ip[1] == 168)) &&
          !RegExp(r'^(pdp_ip|rmnet|ccmni|utun|tun|ppp|ipsec)').hasMatch(a.interfaceName.toLowerCase()))
        a,
  ].take(2).toList();
  final hosts = <String>{};
  void block(List<int> ip, int third) {
    for (var last = 1; last < 255; last++) {
      hosts.add('${ip[0]}.${ip[1]}.$third.$last');
    }
  }

  for (final a in usable) {
    block(a.ip, a.ip[2]);
  }
  for (final a in usable) {
    for (var third = a.ip[2] & ~3, end = third + 4; third < end; third++) {
      block(a.ip, third);
    }
  }
  return (hosts..removeAll([for (final a in own) a.text])).toList();
}

class PairedDevice {
  PairedDevice(this.id, this.name, this.key, this.host, this.port);
  final String id;
  String name;
  final String key;
  String host;
  int port;

  /// When both last agreed; null until then.
  DateTime? syncedAt;
  bool reachable = false;

  /// Whether music was on there when it was last asked.
  bool playing = false;

  /// Its Arion is from before sync was encrypted, so nothing is exchanged.
  bool outdated = false;

  Map<String, dynamic> toJson() => {
    'id': id, 'name': name, 'key': key, 'host': host, 'port': port,
    if (syncedAt != null) 'syncedAt': syncedAt!.millisecondsSinceEpoch,
  };

  static PairedDevice fromJson(Map<String, dynamic> j) =>
      PairedDevice(j['id'] as String, j['name'] as String, j['key'] as String, j['host'] as String, j['port'] as int)
        ..syncedAt = j['syncedAt'] is int ? DateTime.fromMillisecondsSinceEpoch(j['syncedAt'] as int) : null;
}

/// What both had when they last synced with each other.
class _Base {
  SyncState state = {};

  /// The files this device had then.
  Set<String> had = {};

  /// Files both have had: one you delete afterwards isn't copied back.
  Set<String> seen = {};

  /// Pictures agreed on that didn't arrive: entry to (the one owed, what was
  /// here instead).
  Map<String, (String, String?)> owed = {};

  /// Tags agreed on that couldn't be written into the file here, likewise.
  Map<String, (Object?, Object?)> owedTags = {};
}

String _randomHex(int bytes) {
  final random = Random.secure();
  return [for (var i = 0; i < bytes; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

class DeviceSyncService extends ChangeNotifier {
  DeviceSyncService({
    required this.directory,
    required this.user,
    required this.library,
    required this.folders,
    required this.incoming,
    this.podcasts,
    this.settings,
    this.logins,
    this.lyrics,
    this.player,
    this.downloads,
    this.history,
    this.recordsHistory,
    this.deviceName,
    this.bindAddress,
    this.discovery = true,
    Future<List<LocalAddress>> Function()? findAddresses,
    this.candidates,
    DateTime Function()? now,
    this.mostAsked = 2000,
    http.Client? serverClient,
  }) : _serverClient = serverClient ?? httpClient,
       _findAddresses = findAddresses ?? localAddresses,
       _now = now ?? DateTime.now;

  final Directory directory;
  final UserLibrary user;
  final LibraryService library;
  final PodcastLibrary? podcasts;

  /// The names you corrected and, if you want, some of the settings.
  final SettingsService? settings;
  final LoginSync? logins;
  final LyricsService? lyrics;
  final SyncPlayer? player;

  /// A download that failed here can come from a device that has the song.
  final DownloadService? downloads;

  /// What was played, shared with paired devices while [recordsHistory] is on.
  final ListeningHistory? history;
  final bool Function()? recordsHistory;

  /// Your music folders.
  final List<String> Function() folders;

  /// Where a file goes that matches none of them.
  final String Function() incoming;
  final String? deviceName;
  final InternetAddress? bindAddress;
  final bool discovery;
  final Future<List<LocalAddress>> Function() _findAddresses;

  /// Where to look for a device that moved; else [lanHosts].
  final Future<List<String>> Function()? candidates;

  final DateTime Function() _now;

  final http.Client _serverClient;
  late final server = ServerSync._(this, _serverClient);
  late final uploads = UploadFetch._(this);

  static const _port = 47831, _discoveryPort = 47832;

  late final String id;
  final devices = <PairedDevice>[];
  final _bases = <String, _Base>{};
  final _writer = SnapshotWriter();

  HttpServer? _server;
  RawDatagramSocket? _udp;
  Timer? _timer, _announce, _soon, _codeTimer;
  bool _disposed = false;

  /// A sync is running (either way); one at a time.
  bool get busy => _syncing || _answering > 0;

  /// Counted apart: a round here can end while another device's is still
  /// being answered, and the other way round.
  bool _syncing = false;
  int _answering = 0;
  String? error;

  String? _code;
  int _token = 0;
  var _guard = WrongCodeGuard(maxWrong: 5, maxWrongTotal: 10);

  /// Shown to pair another device; null when not pairing.
  String? get code => _code;

  String get name {
    if (deviceName case final given?) return given;
    final host = Platform.localHostname.replaceFirst(RegExp(r'\.(local|lan|home|fritz\.box)$'), '');
    if (host.isNotEmpty && host != 'localhost') return host;
    return Platform.isAndroid ? 'Android' : Platform.isIOS ? 'iPhone' : Platform.operatingSystem;
  }

  File get _file => File(p.join(directory.path, 'device_sync.json'));
  File _baseFile(String device) => File(p.join(directory.path, 'sync_base_$device.json'));

  Future<void> start() async {
    String? saved;
    try {
      final j = await readJsonMap(_file);
      saved = j['id'] as String;
      for (final d in j['devices'] as List) {
        devices.add(PairedDevice.fromJson((d as Map).cast()));
      }
    } catch (_) {
      // Never paired.
    }
    id = saved ?? _randomHex(8);
    // Earlier versions could pair a device with itself.
    devices.removeWhere((d) => d.id == id);
    await _clearFetched(Duration.zero);
    await server._load();
    if (devices.isNotEmpty) await _listen();
    user.addListener(_changedHere);
    _settingsSent = '${settings?.forSync} ${logins?.mark}';
    settings?.addListener(_settingsChanged);
    _choicesSent = lyrics?.choicesRevision;
    lyrics?.addListener(_lyricsChanged);
    logins?.archive.addListener(_settingsChanged);
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => unawaited(syncNow()));
    if (devices.isNotEmpty || server.box != null) unawaited(syncNow());
  }

  int? _choicesSent;
  void _lyricsChanged() {
    final now = lyrics?.choicesRevision;
    if (now == _choicesSent) return;
    _choicesSent = now;
    _changedHere();
  }

  String? _settingsSent;
  void _settingsChanged() {
    final now = '${settings?.forSync} ${logins?.mark}';
    if (now == _settingsSent) return;
    _settingsSent = now;
    _changedHere();
  }

  void _changedHere() {
    if (devices.isEmpty && server.box == null) return;
    server.soon();
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 3), () => unawaited(syncNow()));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _save() => _writer.saveLatestJson(_file, {
    'id': id,
    'devices': [for (final d in devices) d.toJson()],
  });

  Future<void> _listen() async {
    if (_server != null) return;
    final address = bindAddress ?? InternetAddress.anyIPv4;
    try {
      _server = await HttpServer.bind(address, bindAddress == null ? _port : 0);
    } on SocketException {
      _server = await HttpServer.bind(address, 0);
    }
    _server!.listen(_handle, onError: (_) {});
    if (!discovery) return;
    try {
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _discoveryPort, reuseAddress: true);
      _udp!.broadcastEnabled = true;
      _udp!.listen(_heard, onError: (_) {});
      _announce = Timer.periodic(const Duration(seconds: 15), (_) => unawaited(_shout()));
      unawaited(_shout());
    } on SocketException catch (e) {
      debugPrint('Sync can’t look for devices: ${e.osError?.errorCode}');
    }
  }

  /// Listens anew, for a system that closed the old socket while the app
  /// slept, and tells the other devices.
  Future<void> reopen() async {
    final old = _server;
    if (old == null || _disposed) return;
    _server = null;
    _announce?.cancel();
    _udp?.close();
    await old.close(force: true);
    if (_disposed) return;
    await _listen();
    await syncNow();
  }

  List<int> _hello({bool answer = false}) =>
      utf8.encode(jsonEncode({'arion': 1, 'id': id, 'port': _server?.port, if (answer) 'answer': true}));

  /// Tells the network where this device is, so a paired one finds it again
  /// after its address changed.
  Future<void> _shout() async {
    if (devices.isEmpty) return;
    final targets = {'255.255.255.255'};
    for (final a in await _findAddresses()) {
      targets.add('${a.ip[0]}.${a.ip[1]}.${a.ip[2]}.255');
    }
    for (final target in targets) {
      try {
        _udp?.send(_hello(), InternetAddress(target), _discoveryPort);
      } on SocketException {
        // No route right now.
      }
    }
  }

  void _heard(RawSocketEvent event) {
    final datagram = event == RawSocketEvent.read ? _udp?.receive() : null;
    if (datagram == null) return;
    try {
      final j = jsonDecode(utf8.decode(datagram.data)) as Map;
      final device = devices.where((d) => d.id == j['id']).firstOrNull;
      if (j['arion'] != 1 || device == null) return;
      final moved = device.host != datagram.address.address || device.port != j['port'];
      device
        ..host = datagram.address.address
        ..port = j['port'] as int;
      if (j['answer'] != true) _udp?.send(_hello(answer: true), datagram.address, _discoveryPort);
      if (moved || !device.reachable) {
        unawaited(_save());
        unawaited(syncNow());
      }
    } catch (_) {
      // Something else on that port.
    }
  }

  // ---- pairing ----
  /// Shows a code the other device types in. Returns an error, or null.
  Future<String?> showCode() async {
    final addresses = await _findAddresses();
    if (addresses.isEmpty) return tr('Connect to Wi-Fi, or turn on your hotspot, so others can join.');
    try {
      await _listen();
    } on SocketException catch (e) {
      return tr('Could not start sharing: {0}', [e.message]);
    }
    _token = Random.secure().nextInt(65536);
    _guard = WrongCodeGuard(maxWrong: 5, maxWrongTotal: 10);
    _code = encodeJamCode(addresses.first.ip, _server!.port, _token);
    _codeTimer?.cancel();
    _codeTimer = Timer(const Duration(minutes: 5), hideCode);
    _notify();
    return null;
  }

  void hideCode() {
    _codeTimer?.cancel();
    if (_code == null) return;
    _code = null;
    _notify();
  }

  /// Pairs with the device showing [code]. Returns an error, or null.
  Future<String?> pair(String code) async {
    final address = decodeJamCode(code);
    if (address == null) return tr('That isn’t a valid code.');
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      await _listen();
      final mine = Pairing(address.token, typing: true);
      final port = _server!.port, called = name;
      Future<Map?> send(String path, Map<String, Object> body) async {
        final request = await http.postUrl(Uri(scheme: 'http', host: address.host, port: address.port, path: path));
        request.write(jsonEncode(body));
        final response = await request.close().timeout(const Duration(seconds: 20));
        if (response.statusCode != HttpStatus.ok) return null;
        return jsonDecode(await utf8.decoder.bind(response).join()) as Map;
      }

      final refused = tr('The other device refused. Check the code, show a new one, and make sure both devices have the newest Arion.');
      final j = await send('/pair', {'v': 2, 'id': id, 'name': called, 'port': port, 'public': mine.public});
      if (j == null) return refused;
      final other = _device(j['id']);
      if (other == id) return tr('That is this device’s own code.');
      final otherName = j['name'] as String;
      final key = mine.key(j['public'] as String, [id, called, port, other, otherName]);
      final done = await send('/pair-confirm', {'public': mine.public, 'proof': Pairing.proof(key, 'typing')});
      // Proof that it is the device showing the code, not one in between.
      if (done == null || done['proof'] != Pairing.proof(key, 'showing')) return refused;
      await _add(PairedDevice(other, otherName, key, address.host, address.port));
      unawaited(syncNow());
      return null;
    } catch (_) {
      return tr('Couldn’t reach the other device. Both devices need to be on the same Wi-Fi, or one on the other’s hotspot.');
    } finally {
      http.close(force: true);
    }
  }

  /// Another device's id; it names a file here, so nothing else will do.
  static String _device(Object? id) {
    if (id is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) return id;
    throw const FormatException();
  }

  Future<void> _add(PairedDevice device) async {
    devices.removeWhere((d) => d.id == device.id);
    devices.add(device);
    server._welcome.add(device.id);
    // A new pairing starts from nothing: the two libraries are added together.
    _bases.remove(device.id);
    await _deleteBase(device.id);
    await _save();
    _notify();
  }

  Future<void> _deleteBase(String device) async {
    final file = _baseFile(device);
    if (await file.exists()) await file.delete();
  }

  Future<void> remove(PairedDevice device) async {
    devices.remove(device);
    _bases.remove(device.id);
    _handedOut.remove(device.id);
    await _deleteBase(device.id);
    await _save();
    _notify();
  }

  Future<_Base> _base(String device) async {
    final known = _bases[device];
    if (known != null) return known;
    final base = _Base();
    try {
      final j = await readJsonMap(_baseFile(device));
      base.state = (j['state'] as Map).cast<String, Object?>();
      base.had = {...(j['had'] as List).cast<String>()};
      base.seen = {...(j['seen'] as List).cast<String>()};
      base.owed = {
        for (final e in (j['owed'] as Map? ?? const {}).entries)
          e.key as String: ((e.value as List)[0] as String, e.value[1] as String?),
      };
      base.owedTags = {
        for (final e in (j['owedTags'] as Map? ?? const {}).entries) e.key as String: ((e.value as List)[0], e.value[1]),
      };
    } catch (_) {
      // None yet.
    }
    return _bases[device] = base;
  }

  Future<void> _saveBase(String device) {
    final base = _bases[device]!;
    return _writer.saveLatestJson(_baseFile(device), {
      'state': base.state,
      'had': base.had.toList(),
      'seen': base.seen.toList(),
      'owed': {for (final e in base.owed.entries) e.key: [e.value.$1, e.value.$2]},
      'owedTags': {for (final e in base.owedTags.entries) e.key: [e.value.$1, e.value.$2]},
    }, background: base.state.length > 500);
  }

  // ---- files ----
  List<HostFile> _files = const [];

  /// The list each device asks from: what it was given, also when files were
  /// added here since and the places in the list moved.
  final _handedOut = <String, List<HostFile>>{};

  /// The digests of what Arion downloaded here.
  Set<String> _downloaded = const {};
  Map<String, List<Object>> _digests = {};
  bool _digestsRead = false;
  DateTime _listedAt = DateTime(0);
  int _listedRevision = -1;
  /// A file is known by the digest it had when first seen, so new tags or a
  /// new cover don't make it another song: path to id, and id to path.
  Map<String, String>? _ids;
  final _paths = <String, String>{};
  File get _idsFile => File(p.join(directory.path, 'device-sync-ids.json'));
  final _pictures = <String, String>{};

  /// The music folders, without those inside another one.
  List<String> get _roots {
    final all = folders().toSet().toList();
    return [
      for (final f in all)
        if (!all.any((other) => p.isWithin(other, f))) f,
    ];
  }

  /// Lists your own music (not what Arion downloaded: the other device gets
  /// that from your liked songs) and the pictures you gave things.
  Future<void> _list() => _listing ??= _listNow().whenComplete(() => _listing = null);
  Future<void>? _listing;

  /// Path to the digest of the file and of its sound alone.
  Map<String, List<Object?>>? _sounds;

  /// Gives a file whose sound is another recording now a new id. New tags
  /// leave the sound, and with it the id, as it was.
  Future<bool> _noticeReplaced(Map<String, String> ids) async {
    final cache = File(p.join(directory.path, 'device-sync-audio.json'));
    var known = _sounds;
    if (known == null) {
      try {
        known = {for (final e in (await readJsonMap(cache)).entries) e.key: (e.value as List).cast<Object?>()};
      } catch (_) {
        known = {};
      }
      _sounds = known;
    }
    final changed = {
      for (final f in _files)
        if (known[f.abs]?.first != f.digest) f.abs: f.digest,
    };
    if (changed.isEmpty) return false;
    final wanted = [
      for (final f in _files)
        if (changed.containsKey(f.abs)) (f.abs, f.size, f.modifiedMs),
    ];
    // A file that couldn't be read, or changed meanwhile, is left out: what
    // is known about it stays, and it is looked at again.
    final sounds = await Isolate.run(() async {
      final out = <String, String?>{};
      for (final (path, size, modified) in wanted) {
        try {
          final sound = await audioDigest(File(path));
          final stat = await File(path).stat();
          if (stat.size == size && stat.modified.millisecondsSinceEpoch == modified) out[path] = sound;
        } catch (_) {
          // Next time.
        }
      }
      return out;
    });
    var replaced = false;
    for (final path in sounds.keys) {
      final before = known[path]?.elementAtOrNull(1), now = sounds[path];
      if (before != null && now != null && before != now && ids.containsKey(path)) {
        ids[path] = changed[path]!;
        // What you wrote into the old one isn't about this one.
        user.forgetFileEdit('local:$path');
        replaced = true;
      }
      known[path] = [changed[path], now];
    }
    // The new ids first: cut short in between, the next start sees the change
    // again. The other way round it would keep the old id for good.
    if (replaced) {
      await _saveIds();
      if (_writer.failed(_idsFile)) {
        _sounds = null;
        return true;
      }
    }
    await _writer.saveLatestJson(cache, known, background: known.length > 200);
    return replaced;
  }

  Map<String, (int, DateTime, DateTime, String)> _readPictures = const {};

  Future<void> _listNow() async {
    if (library.contentRevision != _listedRevision || DateTime.now().difference(_listedAt) > const Duration(minutes: 2)) {
      final cache = File(p.join(directory.path, 'device-sync-digests.json'));
      if (!_digestsRead) {
        _digestsRead = true;
        try {
          final j = await readJsonMap(cache);
          _digests = {for (final e in j.entries) e.key: (e.value as List).cast<Object>()};
        } catch (_) {
          // Made again.
        }
      }
      _listedRevision = library.contentRevision;
      _listedAt = DateTime.now();
      final roots = _roots, known = _digests;
      final (files, digests) = await Isolate.run(() => listSharedFiles(roots, known));
      final downloaded = {for (final path in user.downloadedPaths) p.normalize(path)};
      // Copies of a download (in another app's folder) aren't yours either.
      final theirs = _downloaded = {
        for (final f in files)
          if (downloaded.contains(p.normalize(f.abs))) f.digest,
      };
      _files = [
        for (final f in files)
          // Hidden folders hold downloads that aren't finished.
          if (!theirs.contains(f.digest) && !f.rel.split('/').any((part) => part.startsWith('.'))) f,
      ];
      if (jsonEncode(digests) != jsonEncode(_digests)) {
        _digests = digests;
        await _writer.saveLatestJson(cache, digests, background: digests.length > 200);
      }
      var ids = _ids;
      if (ids == null) {
        try {
          ids = (await readJsonMap(_idsFile)).cast<String, String>();
        } catch (_) {
          ids = {};
        }
        _ids = ids;
      }
      var added = await _noticeReplaced(ids);
      _paths.clear();
      for (final f in _files) {
        added = added || !ids.containsKey(f.abs);
        _paths[ids.putIfAbsent(f.abs, () => f.digest)] = f.abs;
      }
      if (added) await _saveIds();
    }
    final pictures = <String, String>{};
    final read = <String, (int, DateTime, DateTime, String)>{};
    for (final path in user.syncPictures.toSet()) {
      try {
        final stat = await File(path).stat();
        if (stat.type == FileSystemEntityType.notFound) continue;
        // Read again only when it changed.
        final known = _readPictures[path];
        final sha = known != null && known.$1 == stat.size && known.$2 == stat.modified && known.$3 == stat.changed
            ? known.$4
            : _sha(await File(path).readAsBytes());
        read[path] = (stat.size, stat.modified, stat.changed, sha);
        pictures[path] = sha;
      } on FileSystemException {
        // Gone.
      }
    }
    _readPictures = read;
    _pictures
      ..clear()
      ..addAll(pictures);
  }

  Future<void> _saveIds() => _writer.saveLatestJson(_idsFile, _ids!, background: _ids!.length > 200);

  /// The files this device has and its library knows.
  Set<String> get _have => {
    for (final MapEntry(key: file, value: path) in _paths.entries)
      if (library.byId('local:$path') != null) file,
    for (final id in user.standIns) ...['link:${user.standsInFor(id)!.substring(5)}', 'behind:$id'],
  };

  /// A file that has come takes the place of the online song that stood in
  /// for it.
  void _settleStandIns() {
    for (final id in user.standIns) {
      final path = _paths[user.standsInFor(id)!.substring(5)];
      final file = path == null ? null : library.byId('local:$path');
      if (file == null || !file.isLocal) continue;
      user.settleStandIn(id, file);
      onArrived?.call(id, file);
    }
  }

  /// Told of an online song whose place [file] took.
  void Function(String id, Track file)? onArrived;

  /// The song behind a page link, for a file of which only that is known.
  Future<Track?> Function(String link)? songAtLink;
  final _linkTried = <String, DateTime>{};
  final _standTried = <String>{};
  bool _readingLinks = false;

  /// Whether an online song could stand in for a file [state] lists and this
  /// device doesn't have. Links still to be read are, meanwhile.
  bool _canStandIn(SyncState state) {
    final (:ready, :unread) = user.missingWithLinks(state, _in);
    unawaited(_readLinks(unread));
    // Once each: one in a list that is gone stays as it is.
    return ready.where(_standTried.add).toList().isNotEmpty;
  }

  Future<void> _readLinks(Map<String, String> links) async {
    final read = songAtLink;
    if (read == null || _readingLinks || (settings?.offlineMode ?? false)) return;
    links.removeWhere((_, link) => switch (_linkTried[link]) { final at? => _now().difference(at) < const Duration(hours: 1), _ => false });
    if (links.isEmpty) return;
    _readingLinks = true;
    var found = false;
    try {
      for (final MapEntry(key: file, value: link) in links.entries) {
        if (_disposed) return;
        _linkTried[link] = _now();
        try {
          if (await read(link).timeout(const Duration(seconds: 40)) case final song? when !song.isLocal) {
            user.linkedSongs[file] = (link: link, song: song);
            found = true;
          }
        } catch (e) {
          debugPrint('Could not read a file’s link: ${e.runtimeType}');
        }
      }
    } finally {
      _readingLinks = false;
    }
    if (!found || _disposed) return;
    // Taken up by the next round.
    _last.clear();
    server.soon();
  }

  String? _out(String trackId) {
    if (trackId.startsWith(Track.jamHostPrefix)) return null;
    if (!trackId.startsWith('local:')) return user.standsInFor(trackId) ?? trackId;
    // Also for a file that has since gone: deleting it doesn't unlike it.
    final file = _ids?[trackId.substring(6)];
    return file == null ? null : 'file:$file';
  }

  String? _in(String sent) {
    if (sent.startsWith(Track.jamHostPrefix)) return null;
    // One that stands in for a file here is that file, not itself.
    if (!sent.startsWith('file:')) return sent.startsWith('local:') || user.standsInFor(sent) != null ? null : sent;
    if (user.standInOf(sent) case final id?) return id;
    final path = _paths[sent.substring(5)];
    return path == null ? null : 'local:$path';
  }

  /// This device now: as [peer] should see it, what both had last time, and
  /// what is really here.
  ///
  /// Without [copies], only good for its [_stamp].
  Future<(SyncState, SyncState, SyncState)> _snapshot(String peer, {bool copies = true}) async {
    await _list();
    await lyrics?.loadChoices();
    _settleStandIns();
    user.resolveRemixFiles((sent) => switch (_in(sent)) { final id? when id.startsWith('local:') => id, _ => null }, _paths.keys);
    final base = await _base(peer);
    final own = {
      ...user.syncState(_out, _pictures, last: base.state, find: library.byId),
      ...?podcasts?.syncState(),
      ...?settings?.forSync,
      for (final MapEntry(:key, :value) in (lyrics?.choices(_out) ?? const <String, Map<String, dynamic>>{}).entries) 'lyrics:$key': value,
    };
    // An emptied library (reset, damaged file) must not empty the other one.
    if (!own.keys.any(_ofLibrary) && base.state.keys.where(_ofLibrary).length > 20) {
      base.state = {};
    }
    // Through JSON, as the other side's arrives.
    SyncState sent(SyncState s) => !copies ? s : (jsonDecode(jsonEncode(s)) as Map).cast<String, Object?>();
    final out = sent(keepMissing(own, base.state, _have, base.had));
    // A picture still to come wasn't removed here: it is spoken of as had,
    // until it arrives or you choose another.
    base.owed.removeWhere((key, owed) => !own.containsKey(key) && key.startsWith('pl:') || _pictureIn(own, key) != owed.$2);
    for (final MapEntry(:key, :value) in base.owed.entries) {
      if (key.startsWith('pl:')) {
        out[key] = {...?out[key] as Map?, 'cover': value.$1};
      } else {
        out[key] = value.$1;
      }
    }
    // Nor are the old tags of a file that couldn't be written your choice.
    base.owedTags.removeWhere((key, owed) => own.containsKey(key) && !_same(own[key], owed.$2));
    for (final MapEntry(:key, :value) in base.owedTags.entries) {
      out[key] = value.$1;
    }
    return (out, base.state, sent(own));
  }

  /// Whether [key] is kept in the library's own file. Podcasts and settings
  /// have files of their own, and recently played says nothing about it.
  static bool _ofLibrary(String key) => !const ['recent', 'artist', 'setting', 'show', 'pos', 'heard', 'smartno', 'lyrics'].contains(key.split(':').first);

  static bool _same(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

  static String? _pictureIn(SyncState state, String key) {
    final value = state[key];
    if (!key.startsWith('pl:')) return value as String?;
    return value is Map ? value['cover'] as String? : null;
  }

  /// Brings what [change] makes of this device into it, and returns what was
  /// merged with what is here afterwards. The pictures it needs are fetched
  /// first: then this device is read and changed in one go, so nothing you do
  /// meanwhile is written over.
  Future<(SyncState, String)> _merge(PairedDevice peer, SyncState Function(SyncState mine, SyncState base) change) async {
    final fetched = <String, Uint8List>{};
    final (mine, base, own) = await _snapshot(peer.id);
    final first = change(mine, base);
    for (final key in first.keys) {
      if (!key.startsWith('pl:') && !key.startsWith('cover:') && !key.startsWith('albumcover:')) continue;
      final sha = _pictureIn(first, key);
      if (sha == null || sha == _pictureIn(own, key) || fetched.containsKey(sha)) continue;
      if (await _picture(peer, sha) case final bytes?) fetched[sha] = bytes;
    }
    // One at a time: two devices can send what they have at once, and the
    // second must be merged with what the first one changed.
    final merging = _merging.then((_) async {
      final (mine, base, own) = await _snapshot(peer.id);
      if (beforeApply case final wait?) await wait();
      final merged = change(mine, base);
      await _apply(own, merged, peer, fetched);
      final (_, _, applied) = await _snapshot(peer.id);
      return (merged, jsonEncode(applied));
    });
    _merging = merging.then((_) {}, onError: (_) {});
    return merging;
  }

  Future<void> _merging = Future.value();

  /// For tests: holds up a merge that has read this device and not changed it.
  @visibleForTesting
  Future<void> Function()? beforeApply;

  Future<void> _apply(SyncState before, SyncState after, PairedDevice peer, Map<String, Uint8List> fetched) async {
    final missed = <String>{};
    final applying = user.applySync(
      before,
      after,
      local: _in,
      out: _out,
      find: library.byId,
      // A stand-in with a new link: as when the file itself arrives.
      renewed: (old, next) => onArrived?.call(old, next),
      picture: (sha) async {
        final bytes = fetched[sha] ?? await _picture(peer, sha);
        if (bytes == null) missed.add(sha);
        return bytes;
      },
    );
    unawaited(_readLinks(user.missingWithLinks(after, _in).unread));
    podcasts?.applySync(before, after);
    settings?.applySync(before, after);
    final chosen = <String, Object?>{
      for (final MapEntry(:key, :value) in after.entries)
        // One it doesn't mention stays: an older Arion knows nothing of them.
        if (key.startsWith('lyrics:') && value is Map && !_same(value, before[key])) ?_in(key.substring(7)): value,
    };
    if (chosen.isNotEmpty) await lyrics?.takeChoices(chosen);
    await applying;
    final base = await _base(peer.id);
    base.owedTags = await _retag(before, after, base.owedTags);
    // What the other device has since changed or removed isn't owed any more.
    base.owed.removeWhere((key, owed) => _pictureIn(after, key) != owed.$1);
    for (final key in after.keys) {
      if (!key.startsWith('pl:') && !key.startsWith('cover:') && !key.startsWith('albumcover:')) continue;
      final sha = _pictureIn(after, key);
      if (sha != null && missed.contains(sha)) base.owed[key] = (sha, _pictureIn(before, key));
    }
    if (base.owed.isNotEmpty || base.owedTags.isNotEmpty) _retryLater(peer);
    await _saveBase(peer.id);
  }

  /// Told of a song whose file got new tags from another device.
  void Function(Track track)? onRetagged;

  /// Writes the tags you gave a file on the other device into the copy here.
  /// Returns those that couldn't be written, which the next round tries again:
  /// with what they should say, and what is said here instead.
  Future<Map<String, (Object?, Object?)>> _retag(SyncState before, SyncState after, Map<String, (Object?, Object?)> owed) async {
    final missed = <String, (Object?, Object?)>{};
    var written = false;
    for (final MapEntry(:key, value: tags) in after.entries) {
      if (!key.startsWith('filetags:') || _same(tags, before[key])) continue;
      final id = _in(key.substring('filetags:'.length));
      if (id == null || !id.startsWith('local:') || tags is! Map) {
        // Its file isn't here just now.
        if (owed[key] case final still? when _same(still.$1, tags)) missed[key] = still;
        continue;
      }
      final path = id.substring('local:'.length);
      final here = user.stored(id) ?? library.byId(id);
      final genres = tags['genres'] is List ? (tags['genres'] as List).whereType<String>().toList() : null;
      if (here == null || !TrackMetadata.editable(path)) {
        missed[key] = (tags, before[key]);
        continue;
      }
      if (tags case {'title': final String title, 'artist': final String artist, 'album': final String album}) {
        try {
          beforeRetag?.call();
          await TrackMetadata.write(path, title: title, artist: artist, album: album, genres: genres);
        } catch (e) {
          debugPrint('Could not write synced tags: ${e.runtimeType}');
          missed[key] = (tags, before[key]);
          continue;
        }
        final updated = here.copyWith(title: title, artist: artist, album: album, genres: genres);
        user.noteFileEdit(updated, genres: genres);
        onRetagged?.call(user.withOwnEdits(updated));
        written = true;
      }
    }
    if (written) await library.scan(_roots);
    return missed;
  }

  /// For tests: throws when a file can't be written.
  @visibleForTesting
  void Function()? beforeRetag;

  /// For tests: holds up the answer to another device.
  @visibleForTesting
  Future<void> Function()? beforePull;

  /// While the other device takes its time, it is asked this often whether it
  /// is still there, and has this long to answer.
  @visibleForTesting
  Duration watchEvery = const Duration(seconds: 15), watchWait = const Duration(seconds: 20);

  /// How long nothing may arrive of a file.
  @visibleForTesting
  Duration fileWait = const Duration(seconds: 30);

  /// For tests: whether pictures get across.
  @visibleForTesting
  bool Function()? pictureArrives;

  Future<Uint8List?> _picture(PairedDevice peer, String sha) async {
    if (!(pictureArrives?.call() ?? true)) return null;
    // Not waited for one after the other: they stay owed until it is back.
    if (_silentSince[peer.id] case final since? when DateTime.now().difference(since) < const Duration(seconds: 10)) return null;
    for (final MapEntry(key: path, value: digest) in _pictures.entries) {
      if (digest == sha) return File(path).readAsBytes();
    }
    if (peer.id == ServerSync._id) return server._picture(sha);
    final bytes = await _get(peer, '/picture/$sha');
    return bytes != null && _sha(bytes) == sha ? bytes : null;
  }

  /// Where a file of the other device goes here: the folder of the same name,
  /// else into the incoming one.
  (String, String) _place(String relative) {
    final label = relative.split('/').first;
    // Android lets an app write only into its own corner of shared storage.
    if (!Platform.isAndroid) {
      for (final root in _roots) {
        if (p.basename(root) == label) return (root, relative.substring(label.length + 1));
      }
    }
    return (incoming(), relative.substring(label.length + 1));
  }

  /// Music being copied from a device: which, how many are here, of how many.
  ({String device, int done, int total})? copying;

  /// One copy at a time, whichever device it is from: two of them may have
  /// the same file, which would be written to the same partial file twice.
  Future<void> _pulling = Future.value();
  Future<void> _pull(PairedDevice peer) {
    final pull = _pulling.then((_) => _pullNow(peer));
    _pulling = pull.catchError((Object _) {});
    return pull;
  }

  /// Copies the files [peer] has and this device never did.
  Future<void> _pullNow(PairedDevice peer) async {
    await _list();
    final listing = await _get(peer, '/files');
    if (listing == null) {
      _retryLater(peer);
      return;
    }
    var failed = 0;
    final base = await _base(peer.id);
    final client = _fileClient(peer);
    var copied = 0;
    try {
      final todo = <Map>[];
      for (final f in (jsonDecode(utf8.decode(listing)) as List).cast<Map>()) {
        final file = f['id'] as String;
        if (_paths.containsKey(file)) base.seen.add(file);
        // The old music transfer left bare copies of downloads on the other device.
        if (_downloaded.contains(f['sha'])) continue;
        if (FileSyncClient.safePath(f['p']) == null || _paths.containsKey(file) || base.seen.contains(file)) continue;
        todo.add(f);
      }
      for (final (number, f) in todo.indexed) {
        if (_disposed) break;
        copying = (device: peer.id, done: number, total: todo.length);
        _notify();
        final file = f['id'] as String, sha = f['sha'] as String, path = FileSyncClient.safePath(f['p'])!;
        // The same bytes under another name came a moment ago.
        if (base.seen.contains(file)) continue;
        final (root, rest) = _place(path);
        // FileSyncClient wants a folder and a name below the root.
        var inside = rest.contains('/') ? rest : '${p.basename(root)}/$rest';
        final under = rest.contains('/') ? root : p.dirname(root);
        var entry = SyncEntry(f['i'] as int, inside, f['s'] as int, f['m'] as int, sha);
        // Another song with the same name is there: both stay, this one under
        // a name of its own (a file of the same song is known by its id).
        for (var n = 2; await File(FileSyncClient.destination(under, entry)).exists() && n < 100; n++) {
          final dot = p.extension(rest);
          inside = '${(rest.contains('/') ? rest : '${p.basename(root)}/$rest').replaceFirst(RegExp('${RegExp.escape(dot)}\$'), '')} ($n)$dot';
          entry = SyncEntry(f['i'] as int, inside, f['s'] as int, f['m'] as int, sha);
        }
        // Every name is taken: said to be left over, not copied.
        if (await File(FileSyncClient.destination(under, entry)).exists()) {
          failed++;
          continue;
        }
        try {
          Directory(under).createSync(recursive: true);
          final put = await client.fetch(entry, under, keepExisting: true);
          final planned = FileSyncClient.destination(under, entry);
          _ids![p.join(p.dirname(planned), p.basename(put))] = file;
          base.seen.add(file);
          copied++;
          // A long first copy cut short doesn't start over.
          if (copied % 25 == 0) await _saveIds();
        } catch (e) {
          debugPrint('Could not copy a file: ${e.runtimeType}');
          failed++;
          // Gone from the network: the rest comes when it is back.
          if (e is! SyncException && !await _isThere(peer)) break;
        }
      }
    } finally {
      client.close();
      copying = null;
      _notify();
    }
    if (failed > 0) {
      _retryLater(peer);
    } else {
      _incomplete.remove(peer.id);
    }
    if (copied > 0) {
      await _saveIds();
      _listedRevision = -1;
      await library.scan(_roots);
      await _list();
    }
    await _saveBase(peer.id);
    await _pullFailed(peer);
  }

  /// Devices some of whose files didn't arrive, and when to try again: the
  /// round can't be skipped for "nothing changed" while files are missing.
  final _incomplete = <String, DateTime>{};
  static const retryAfter = Duration(minutes: 2);

  /// Devices the listening history or logins didn't reach, and when to try
  /// again.
  final _unsent = <String, DateTime>{};

  void _retryLater(PairedDevice peer) => _incomplete[peer.id] = DateTime.now().add(retryAfter);

  /// Downloads offered to a paired device; their numbers start at [_offerBase].
  final _offered = OfferBook();
  static const _offerBase = 1 << 30;

  /// When each failed song was last looked for on each device.
  final _tried = <(String, String), DateTime>{};
  static const askAgain = Duration(minutes: 30);

  /// The songs each device is still to be asked to fetch, and the devices
  /// being asked.
  final _toFetch = <String, Set<String>>{};
  final _asking = <String>{};

  /// How many songs are looked for in one round; the rest come in the next.
  final int mostAsked;

  bool _triedLately(PairedDevice peer, String id) => _tried[(peer.id, id)]?.isAfter(_now().subtract(askAgain)) ?? false;

  /// Whether a failed song is due to be looked for on [peer] again. Nothing
  /// else changes when the time comes, so this is a reason for a round itself.
  Future<bool> _recoveryDue(PairedDevice peer) async {
    final service = downloads;
    if (service == null || service.offline || !service.failed.any((t) => !_triedLately(peer, t.id))) return false;
    return service.mayFetchNow();
  }

  /// Whether only the very recording will do: remixes are cut to fit it.
  static bool _strict(DownloadService service, Track t) =>
      (service.exactOnly?.call(t) ?? false) || (service.hasRemix?.call(t) ?? false);

  /// Asks [peer] for the songs whose download failed here.
  Future<void> _pullFailed(PairedDevice peer) async {
    final service = downloads;
    if (service == null || service.offline || !await service.mayFetchNow()) return;
    // Those not looked for lately, so that a long list is worked through.
    final failed = {for (final t in service.failed.where((t) => !_triedLately(peer, t.id)).take(mostAsked)) t.id: t};
    if (failed.isEmpty) return;
    // A copy it already has may be another cut: not for those.
    final ids = [for (final t in failed.values) if (!_strict(service, t)) t.id];
    final offered = <Map>[];
    // Asked 200 songs at a time.
    for (var from = 0; from < ids.length; from += 200) {
      final batch = ids.skip(from).take(200).toList();
      final answer = await _post(peer, '/have', {
        'port': _openPort,
        'ids': batch,
        'recordings': {
          for (final id in batch)
            if (failed[id] case final t? when !t.isLocal && !t.isPodcast &&
                !t.isRadio && t.album != 'Unknown album' && t.duration != null)
              id: [t.rawTitle, t.rawArtist, t.album, t.duration!.inMilliseconds],
        },
        'explicit': [for (final id in batch) if (failed[id]!.explicit) id],
      });
      if (answer == null) return;
      offered.addAll((answer['songs'] as List).cast<Map>());
    }
    for (final id in failed.keys) {
      _tried[(peer.id, id)] = _now();
    }
    for (final f in offered) {
      if (failed.remove(f['id']) case final track?) await _take(peer, service, track, (_, _) async => f);
    }
    // What it hasn't got, it is asked to fetch: it may reach a source that
    // this device can't. Not waited for: that can take minutes.
    (_toFetch[peer.id] ??= {}).addAll([
      for (final t in failed.values)
        if (!t.isLocal && !t.isPodcast && !t.isRadio) t.id,
    ]);
    unawaited(_askToFetch(peer, service));
  }

  /// Puts the file [peer] offers for a failed download in its place.
  Future<void> _take(PairedDevice peer, DownloadService service, Track track,
      Future<Map?> Function(Directory staging, RequestCancellation cancellation) offer) async {
    final client = _fileClient(peer);
    try {
      await service.accept(track, p.dirname(incoming()), (staging, cancellation) async {
        final f = await offer(staging, cancellation);
        final extension = '${f?['ext']}'.toLowerCase();
        if (f == null || !audioExtensions.contains(extension)) return null;
        final entry = SyncEntry(f['i'] as int, '${p.basename(staging.path)}/song$extension', f['s'] as int, 0, f['sha'] as String);
        await client.fetch(entry, staging.parent.path, cancelled: () => cancellation.isCancelled);
        return File(FileSyncClient.destination(staging.parent.path, entry));
      });
    } catch (e) {
      debugPrint('Could not copy a song: ${e.runtimeType}');
    } finally {
      client.close();
    }
  }

  Future<void> _askToFetch(PairedDevice peer, DownloadService service) async {
    if (!_asking.add(peer.id)) return;
    final queue = _toFetch[peer.id]!;
    try {
      while (queue.isNotEmpty) {
        if (_disposed || _server == null || !peer.reachable || service.offline || !await service.mayFetchNow()) {
          // Not asked after all.
          for (final id in queue) {
            _tried.remove((peer.id, id));
          }
          queue.clear();
          return;
        }
        final id = queue.first;
        queue.remove(id);
        final track = service.failed.where((t) => t.id == id).firstOrNull;
        if (track == null) {
          // Got meanwhile, or another device is at it: still due here if that
          // one fails.
          _tried.remove((peer.id, id));
          continue;
        }
        var answered = true;
        await _take(peer, service, track, (_, cancellation) async {
          final answer = await Future.any([
            _post(peer, '/fetch', {'port': _openPort, 'track': track.toPortableJson(), 'exact': _strict(service, track)},
                wait: const Duration(minutes: 10)),
            cancellation.signal.then((_) => null),
          ]);
          answered = answer != null || cancellation.isCancelled;
          return (answer?['songs'] as List?)?.cast<Map>().firstOrNull;
        });
        _tried[(peer.id, id)] = _now();
        // Gone, or an Arion that can't do this yet: the rest wait as long.
        if (!answered) {
          queue.clear();
          return;
        }
      }
    } finally {
      _asking.remove(peer.id);
    }
  }

  // Fetching for a paired device: kept apart from your library and downloads.
  Directory get _forPeers => Directory(p.join(directory.path, 'sync_fetched'));
  final _fetchSlots = TaskSlots(2);
  final _fetching = <String, Future<List<Map<String, Object>>>>{};

  Future<List<Map<String, Object>>> _fetchFor(Object? raw, {required bool exact}) async {
    final service = downloads;
    final track = trackFromExternalJson(raw);
    if (service == null || track == null || !track.isDownloadable || track.isLocal || track.isPodcast || track.isRadio) return const [];
    if (!exact) {
      final have = await _offer([track.id], const {});
      if (have.isNotEmpty) return have;
    }
    final key = '${track.id}|$exact';
    return _fetching[key] ??= _fetchSlots.run(() async {
      try {
        await _clearFetched(const Duration(hours: 1));
        // Stops with Offline Mode, or without Wi-Fi where only that may be used.
        final file = await service.fetchCopy(track, Directory(p.join(_forPeers.path, _sha(utf8.encode(key)))), exact: exact, background: true);
        final size = await file.length();
        final sha = (await sha256.bind(file.openRead()).first).toString();
        return [<String, Object>{'id': track.id, 'i': _offerBase + _offered.add(file.path), 's': size, 'sha': sha, 'ext': p.extension(file.path)}];
      } catch (e) {
        debugPrint('Could not fetch a song for a paired device: ${e.runtimeType}');
        return <Map<String, Object>>[];
      }
    }).whenComplete(() {
      _fetching.remove(key);
    });
  }

  /// Removes what was fetched for others longer than [age] ago.
  Future<void> _clearFetched(Duration age) async {
    try {
      if (!await _forPeers.exists()) return;
      await for (final entry in _forPeers.list()) {
        if (DateTime.now().difference((await entry.stat()).modified) >= age) await entry.delete(recursive: true);
      }
    } on FileSystemException {
      // Tried again another time.
    }
  }

  /// A copy of [track] that a paired device has downloaded, fetched into
  /// [into] to play now. Null when none of them answers or has it, or once
  /// [cancelled] says it is no longer wanted.
  Future<File?> borrow(Track track, Directory into, {bool Function()? cancelled, bool reachableOnly = false, bool flacOnly = false}) async {
    if (_server == null || track.isLocal || track.isPodcast || track.isRadio) return null;
    bool stopped() => cancelled?.call() ?? false;
    // All asked at once, so one that doesn't answer holds nobody up.
    final answers = Stream.fromFutures([
      // Those that didn't answer last time would only make a download wait.
      for (final peer in [...devices].where((d) => !reachableOnly || d.reachable))
        _post(peer, '/have', {
          'port': _openPort,
          'ids': [track.id],
          'explicit': [if (track.explicit) track.id],
          'recordings': {
            if (track.album != 'Unknown album' && track.duration != null)
              track.id: [track.rawTitle, track.rawArtist, track.album, track.duration!.inMilliseconds],
          },
        }, wait: const Duration(seconds: 6)).then((answer) => (peer, answer)),
    ]);
    await for (final (peer, answer) in answers) {
      if (stopped()) return null;
      final f = (answer?['songs'] as List?)?.cast<Map>().firstOrNull;
      if (f == null) continue;
      final extension = '${f['ext']}'.toLowerCase(), sha = '${f['sha']}';
      // The digest names the file, so it has to be one.
      if (!audioExtensions.contains(extension) || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) continue;
      if (flacOnly && extension != '.flac') continue;
      final file = File(p.join(into.path, '$sha$extension'));
      if (await file.exists()) return file;
      // One transfer per file, stopped only when nobody waits for it.
      var running = _borrowing[file.path];
      if (running == null) {
        final waiting = <bool Function()>[];
        Future<File> fetch() async {
          final client = _fileClient(peer);
          try {
            await into.create(recursive: true);
            final entry = SyncEntry(f['i'] as int, '${p.basename(into.path)}/$sha$extension', f['s'] as int, 0, sha);
            await client.fetch(entry, into.parent.path, cancelled: () => waiting.every((gone) => gone()));
            return File(FileSyncClient.destination(into.parent.path, entry));
          } finally {
            client.close();
            _borrowing.remove(file.path);
          }
        }
        waiting.add(stopped);
        running = _borrowing[file.path] = (fetch(), waiting);
      } else {
        running.$2.add(stopped);
      }
      try {
        return await running.$1;
      } catch (e) {
        debugPrint('Could not borrow a song: ${e.runtimeType}');
      }
    }
    return null;
  }

  final _borrowing = <String, (Future<File>, List<bool Function()>)>{};

  Future<List<Map<String, Object>>> _offer(List<String> ids, Map recordings, [Set<Object?> explicit = const {}]) async {
    final songs = <Map<String, Object>>[];
    final byTitle = <String, List<Track>>{};
    if (recordings.isNotEmpty) {
      for (final track in user.downloadedTracksForDisplay) {
        if (!track.isLocal && !track.isPodcast && !track.isRadio) {
          (byTitle[track.rawTitle.trim().toLowerCase()] ??= []).add(track);
        }
      }
    }
    for (final id in ids.take(200)) {
      final track = user.stored(id);
      final path = (track == null ? null : user.downloadedPath(track)) ??
          _equivalentDownload(id, recordings[id], byTitle, explicit: explicit.contains(id));
      if (path == null) continue;
      try {
        final file = File(path);
        final stat = await file.stat();
        final size = await file.length();
        // The list of files has most of them already.
        final sha = switch (_digests[path]) {
          [final int s, final int modified, final int changed, final String digest]
              when s == size && modified == stat.modified.millisecondsSinceEpoch && changed == stat.changed.millisecondsSinceEpoch =>
            digest,
          _ => (await sha256.bind(file.openRead()).first).toString(),
        };
        songs.add({'id': id, 'i': _offerBase + _offered.add(path), 's': size, 'sha': sha, 'ext': p.extension(path)});
      } on FileSystemException {
        // Gone.
      }
    }
    return songs;
  }

  String? _equivalentDownload(String id, Object? raw, Map<String, List<Track>> byTitle, {required bool explicit}) {
    if (raw case [String title, String artist, String album, int millis]
        when title.trim().isNotEmpty && artist.trim().isNotEmpty &&
            artist != 'Unknown artist' && album.trim().isNotEmpty &&
            album != 'Unknown album' && millis > 0) {
      final wanted = Track(
        id: id,
        title: title,
        artist: artist,
        album: album,
        duration: Duration(milliseconds: millis),
        origin: TrackOrigin.link,
        explicit: explicit,
      );
      for (final option in byTitle[title.trim().toLowerCase()] ?? const <Track>[]) {
        if (option.id == id || !user.sameDownload(wanted, option)) continue;
        final path = user.downloadedPath(option);
        if (path != null) return path;
      }
    }
    return null;
  }

  // ---- one round ----
  final _last = <String, (String, String)>{};

  Future<String> _stamp(SyncState state) async {
    final session = player?.sessionSnapshot();
    final fetched = '${user.downloadedPaths.length}|${downloads?.failed.map((t) => t.id).join(',')}';
    // What is queued and playing, not the clock: while a song plays its time
    // changes all the time, and that alone is no reason for a whole round.
    final order = session?['order'] as List?;
    // Playing or not, and where it stopped: a pause or a seek is a reason for
    // a round, the seconds passing while a song plays are not.
    // Paused, also when the queue was last touched: a change that keeps every
    // song where it was in this list still counts.
    final place = player?.playing ?? false ? 'on' : '${session?['positionMs']}|${session?['at']}';
    final playing = session == null
        ? ''
        : '${session['index']}|${order?.length}|${order?.map((t) => t is Map ? t['id'] : '').join(',')}|${session['shuffle']}|${session['smart']}|${session['repeat']}|$place';
    return _sha(utf8.encode('$fetched|${_shared?.syncMark}|${logins?.mark}|${jsonEncode(state)}|$playing|${(_files.map((f) => f.digest).toList()..sort()).join()}'));
  }

  /// Brings this device and every paired one that answers up to date.
  Future<void> syncNow({bool force = false}) async {
    unawaited(server.sync(force: force));
    if (devices.isNotEmpty || server.box != null) unawaited(uploads.run());
    if (busy || _disposed) return;
    _syncing = true;
    try {
      for (final peer in [...devices]) {
        try {
          await _round(peer, force);
        } catch (e) {
          // Also an answer that makes no sense: the other devices still get their turn.
          debugPrint('Sync failed: ${e.runtimeType}');
          peer.reachable = false;
        }
      }
    } finally {
      _syncing = false;
      _notify();
    }
    unawaited(_askPlaying());
  }

  /// A paired device with music on, for the devices button.
  PairedDevice? get playingElsewhere => devices.where((d) => d.reachable && d.playing).firstOrNull;

  /// Asks the others what is on there, along with every sync: another round of
  /// its own would cost battery. Not while music is on here, which goes first.
  Future<void> _askPlaying() async {
    if (_disposed || player == null) return;
    if (player!.playing) {
      // Old news by the time this one is paused.
      for (final peer in devices) {
        peer.playing = false;
      }
      return;
    }
    for (final peer in [...devices]) {
      // One that is gone was just found out by the sync.
      if (peer.reachable && !peer.outdated) await remoteState(peer).catchError((Object _) => null);
    }
  }

  /// Where the other device reaches this one. A round still running when sync
  /// is stopped ends here.
  int get _openPort => _server?.port ?? (throw const SocketException.closed());

  /// Until your folders have been read, a song can look gone when it isn't.
  bool get _ready => library.hasScanned && !library.scanning;

  /// The networks each device was last looked for on, and when.
  final _searched = <String, (String, DateTime)>{};
  final _searching = <String>{};
  static const searchEvery = Duration(minutes: 2);

  /// Looks for [peer] at its new address. Announcements aren't enough: iOS
  /// lets none through, and after a network change both can hold stale ones.
  /// Only the device that has the pairing's key can answer the ping.
  Future<void> _search(PairedDevice peer, bool force) async {
    if (!_searching.add(peer.id)) return;
    try {
      final own = await _findAddresses();
      final networks = own.map((a) => a.text).join(',');
      final last = _searched[peer.id];
      if (!force && last != null && last.$1 == networks && DateTime.now().difference(last.$2) < searchEvery) return;
      _searched[peer.id] = (networks, DateTime.now());
      final hosts = await candidates?.call() ?? lanHosts(own);
      final ports = {peer.port, _port};
      // A few at a time: iOS allows an app 256 open files.
      for (var from = 0; from < hosts.length; from += 32) {
        if (_disposed || _server == null || peer.reachable || !devices.contains(peer)) return;
        final open = await Future.wait([
          for (final host in hosts.skip(from).take(32))
            for (final port in ports) _listening(host, port),
        ]);
        for (final (host, port) in open.nonNulls) {
          if (await _get(PairedDevice(peer.id, peer.name, peer.key, host, port), '/ping') == null) continue;
          if (_disposed || !devices.contains(peer)) return;
          peer
            ..host = host
            ..port = port;
          await _save();
          unawaited(syncNow());
          return;
        }
      }
    } finally {
      _searching.remove(peer.id);
    }
  }

  Future<(String, int)?> _listening(String host, int port) async {
    try {
      (await Socket.connect(host, port, timeout: const Duration(milliseconds: 700))).destroy();
      return (host, port);
    } on SocketException {
      return null;
    }
  }

  /// Devices that didn't answer the last time.
  final _away = <String>{};

  Future<void> _round(PairedDevice peer, bool force) async {
    final ping = await _get(peer, '/ping');
    // Back after a while: what was left over isn't waited for any longer.
    if (ping != null && _away.remove(peer.id) && _incomplete.containsKey(peer.id)) _incomplete[peer.id] = DateTime.now();
    if (ping == null) _away.add(peer.id);
    peer.reachable = ping != null;
    if (ping == null && !peer.outdated) unawaited(_search(peer, force));
    if (ping == null || !_ready) return;
    final pong = jsonDecode(utf8.decode(ping)) as Map;
    final theirs = pong['stamp'] as String;
    final through = await _throughServer(peer, pong['server']);
    var (state, _, _) = await _snapshot(peer.id, copies: false);
    final retryAt = _incomplete[peer.id];
    final again = _unsent[peer.id];
    final retry = retryAt != null && !DateTime.now().isBefore(retryAt) || again != null && !DateTime.now().isBefore(again);
    if (!force && !retry && !await _recoveryDue(peer) && (retryAt != null || _last[peer.id] == (await _stamp(state), theirs))) return;
    _notify();
    await _pull(peer);
    if (_silentSince.containsKey(peer.id)) {
      _away.add(peer.id);
      peer.reachable = false;
      return;
    }
    // The other one copies what it is missing from here.
    if (await _post(peer, '/pull', {'port': _openPort}, wait: const Duration(hours: 1)) == null) {
      if (_silentSince.containsKey(peer.id)) {
        _away.add(peer.id);
        peer.reachable = false;
      }
      return;
    }
    if (through) {
      peer.syncedAt = DateTime.now();
      _unsent.remove(peer.id);
      await _save();
      (state, _, _) = await _snapshot(peer.id, copies: false);
      _last[peer.id] = (await _stamp(state), theirs);
      return;
    }
    (state, _, _) = await _snapshot(peer.id);
    final session = _outSession(player?.sessionSnapshot());
    // Without a base (a reset device) it can't say what it deleted: the
    // other one must then merge as if for the first time.
    final fresh = (await _base(peer.id)).state.isEmpty;
    final answer = await _post(peer, '/sync', {'port': _openPort, 'state': state, 'session': session, 'fresh': fresh});
    if (answer == null) return;
    final merged = (answer['state'] as Map).cast<String, Object?>();
    // What changed here meanwhile stays, and is still to be sent.
    var changedSince = false;
    final (_, applied) = await _merge(peer, (now, _) {
      // [now] as it was sent, or changed since.
      changedSince = jsonEncode(now) != jsonEncode(state);
      return merge3(state, now, merged);
    });
    await _adopt(answer['session']);
    final base = await _base(peer.id);
    base
      ..state = merged
      ..had = _have
      ..seen.addAll(_paths.keys);
    // The library first: a base ahead of it would make what was never written
    // look removed after a crash.
    if (!await _written()) throw const FileSystemException('The library could not be saved');
    await _saveBase(peer.id);
    // What is played from here on isn't in what is sent.
    final playsSent = _shared?.localChanges;
    var missed = false;
    // An older Arion doesn't know this and says nothing.
    if (_shared case final plays?) {
      final theirPlays = await _post(peer, '/history', {'port': _openPort, 'history': plays.toSync(_out)});
      missed = theirPlays == null;
      _takeHistory(theirPlays?['history']);
    }
    if (logins case final logins?) {
      final theirs = await _post(peer, '/logins', {'port': _openPort, 'logins': logins.toSync()});
      missed = missed || theirs == null;
      await logins.take(theirs?['logins']);
    }
    final done = await _post(peer, '/ack', {'port': _openPort});
    if (done == null) return;
    peer.syncedAt = DateTime.now();
    await _save();
    // What didn't get across is tried again, without holding up other changes.
    if (missed) {
      _unsent[peer.id] = DateTime.now().add(retryAfter);
    } else {
      _unsent.remove(peer.id);
    }
    final (after, _, ownAfter) = await _snapshot(peer.id);
    // Something changed here that the other one hasn't been told: not settled.
    if (changedSince || jsonEncode(ownAfter) != applied || _shared?.localChanges != playsSent) {
      _last.remove(peer.id);
    } else {
      _last[peer.id] = (await _stamp(after), done['stamp'] as String);
    }
  }

  /// For each device, the server's library that both were known to have.
  final _agreed = <String, int>{};

  /// Tells [peer] of the server, or is told. Then whether both leave the
  /// library to it, so that only files go over Wi-Fi.
  Future<bool> _throughServer(PairedDevice peer, Object? theirs) async {
    // An older Arion says nothing.
    if (theirs is! Map) return false;
    final mine = server.box?.mark;
    final box = theirs['box'];
    if (mine != box && (box == null ? theirs['left'] != mine && server._for(peer) != null : mine == null && box != server.left)) {
      final answer = await _post(peer, '/server', {'port': _openPort, 'server': server._for(peer)});
      await server._offered(answer?['server']);
      return false;
    }
    if (mine == null || mine != box || theirs['works'] != true || !server._works) return false;
    // Should the server fail later, they go on from what both have now.
    final v = server._libraryVersion;
    if (v != 0 && theirs['v'] == v && _agreed[peer.id] != v) {
      final there = await _base(ServerSync._id), base = await _base(peer.id);
      base
        ..state = there.state
        ..had = there.had
        ..seen.addAll(there.seen);
      await _saveBase(peer.id);
      _agreed[peer.id] = v;
    }
    return true;
  }

  /// Waits for what was just changed to be on disk.
  Future<bool> _written() async {
    await podcasts?.flush();
    return user.flushed();
  }

  // ---- listening history ----
  ListeningHistory? get _shared => recordsHistory?.call() ?? true ? history : null;

  void _takeHistory(Object? theirs) {
    if (theirs is! Map) return;
    _shared?.mergeSynced(theirs.cast(), local: (sent) {
      final id = _in(sent);
      return id == null ? null : library.byId(id);
    });
  }

  // ---- where you left off ----
  Object? _sessionContext(Object? raw, String? Function(String) convert) {
    if (raw is! Map || raw['tracks'] is! List) return raw;
    return {
      ...raw,
      'tracks': [for (final id in (raw['tracks'] as List).whereType<String>()) ?convert(id)],
    };
  }

  Map<String, dynamic>? _outSession(Map<String, dynamic>? session) {
    session = session == null ? null : PlayQueue.withoutJamFiles(session);
    if (session == null) return null;
    Object? song(Map json) {
      final id = json['id'] as String;
      if (id.startsWith(Track.jamHostPrefix)) return null;
      if (id.startsWith('local:') || user.standsInFor(id) != null) return _out(id);
      // The online song itself, not this device's downloaded copy.
      return (user.stored(id) ?? Track.fromJson(json.cast<String, dynamic>())).toPortableJson();
    }

    final order = <Object>[];
    final queued = {for (final k in (session['queued'] as List? ?? const [])) k as int};
    final sentQueued = <int>[];
    var index = 0;
    for (final (i, json) in (session['order'] as List).cast<Map>().indexed) {
      final sent = song(json);
      if (sent == null) {
        if (i == session['index']) return null;
        continue;
      }
      if (i == session['index']) index = order.length;
      if (queued.contains(i)) sentQueued.add(order.length);
      order.add(sent);
    }
    return {
      ...session,
      'order': order,
      'index': index,
      'original': [for (final id in (session['original'] as List? ?? const [])) ?_out('$id')],
      'queued': sentQueued,
      for (final key in const ['suggested', 'kept'])
        if (session[key] case final List<dynamic> ids) key: [for (final id in ids) ?_out('$id')],
      'context': _sessionContext(session['context'], _out),
    };
  }

  Future<void> _adopt(Object? raw) async {
    final listener = player;
    if (raw is! Map || listener == null || listener.playing || listener.jamOn) return;
    final mine = listener.sessionSnapshot()?['at'] as int? ?? 0;
    if (raw['at'] is! int || raw['at'] as int <= mine) return;
    // Songs of the queue that are only known by a page link are looked up,
    // for the next round.
    unawaited(_readLinks({
      for (final sent in (raw['order'] is List ? raw['order'] as List : const []))
        if (sent is String && sent.startsWith('file:') && _in(sent) == null)
          for (final base in _bases.values)
            if (base.state['links:$sent'] case {'own': final String link}) sent: link,
    }));
    final session = _inSession(raw);
    if (session != null) await listener.adoptSession(session);
  }

  /// Another device's queue with this device's songs in it; null when the
  /// song it is on isn't here.
  Map<String, dynamic>? _inSession(Map sent) {
    // Older versions still send them.
    final raw = PlayQueue.withoutJamFiles(sent.cast());
    if (raw == null) return null;
    final order = <Map<String, dynamic>>[];
    final queued = {for (final k in (raw['queued'] as List? ?? const [])) k as int};
    final keptQueued = <int>[];
    var index = 0;
    // What each sent id is here: the other lists name the same songs.
    final became = <String, String>{};
    for (final (i, sent) in (raw['order'] as List).indexed) {
      Map<String, dynamic>? json;
      if (sent is String) {
        final id = _in(sent);
        json = switch (id) {
          final id? => library.byId(id),
          // Not here and in no list: its links are still known.
          _ => [for (final base in _bases.values) ?user.standInFor(base.state, sent)].firstOrNull,
        }?.toJson();
      } else if (sent is Map && sent['origin'] != TrackOrigin.local.name &&
          sent['id'] is String && !(sent['id'] as String).startsWith(Track.jamHostPrefix)) {
        json = sent.cast();
      }
      if (json == null) {
        if (i == raw['index']) return null;
        continue;
      }
      if (i == raw['index']) index = order.length;
      if (queued.contains(i)) keptQueued.add(order.length);
      order.add(json);
      became['${sent is Map ? sent['id'] : sent}'] = '${json['id']}';
    }
    if (order.isEmpty) return null;
    String? mine(String sent) => became[sent] ?? _in(sent);
    return {
      ...raw.cast<String, dynamic>(),
      'order': order,
      'index': index,
      'original': [for (final id in (raw['original'] as List? ?? const [])) ?mine('$id')],
      'queued': keptQueued,
      for (final key in const ['suggested', 'kept'])
        if (raw[key] case final List<dynamic> ids) key: [for (final id in ids) ?mine('$id')],
      'context': _sessionContext(raw['context'], mine),
    };
  }

  // ---- remote control ----
  /// Commands are only taken with a stamp this run of the app gave out in
  /// the last half minute.
  final _run = _randomHex(8);
  final _uptime = Stopwatch()..start();
  static const _stampLife = Duration(seconds: 30);

  String get _nowStamp => '$_run:${_uptime.elapsedMilliseconds}';

  bool _fresh(Object? stamp) {
    if (stamp case final String s when s.startsWith('$_run:')) {
      final at = int.tryParse(s.substring(_run.length + 1));
      return at != null && _uptime.elapsedMilliseconds - at <= _stampLife.inMilliseconds;
    }
    return false;
  }

  Future<Map<String, dynamic>?> _remote(PairedDevice peer, Map<String, dynamic> body, {Duration wait = const Duration(seconds: 15)}) =>
      _post(peer, '/remote', {'port': _openPort, ...body}, wait: wait);

  void _playingThere(PairedDevice peer, bool playing) {
    if (peer.playing == playing) return;
    peer.playing = playing;
    _notify();
  }

  /// What [peer] is playing; null when it doesn't answer.
  Future<RemoteState?> remoteState(PairedDevice peer) async {
    if (_server == null) return null;
    final answer = await _remote(peer, {'do': 'state'});
    peer.reachable = answer != null;
    final state = answer == null ? null : RemoteState(answer['stamp'] as String, (answer['now'] as Map?)?.cast());
    _playingThere(peer, state?.playing ?? false);
    return state;
  }

  Future<Map<String, dynamic>?> _command(PairedDevice peer, String action,
      {Map<String, dynamic> extra = const {}, Duration wait = const Duration(seconds: 15)}) async {
    final state = await remoteState(peer);
    if (state == null) return null;
    return _remote(peer, {'do': action, 'stamp': state.stamp, ...extra}, wait: wait);
  }

  /// Presses a button on [peer]: play, pause, next, previous, seek or volume.
  Future<bool> control(PairedDevice peer, String action, [num? value, String? only]) async {
    final answer = await _command(peer, action, extra: {'value': value, 'only': ?only});
    return answer != null && answer['done'] != false;
  }

  String get _noAnswer => tr('Couldn’t reach that device. Arion has to be open on it.');
  String get _notHere => tr('The song that’s playing isn’t on both devices yet.');

  /// Moves what [peer] is playing to this device. Returns an error, or null.
  Future<String?> playHere(PairedDevice peer) async {
    final listener = player;
    if (listener == null) return null;
    if (listener.jamOn) return _inJam;
    final asked = listener.playRequests;
    final answer = await _command(peer, 'session');
    if (answer == null) return _noAnswer;
    if (answer['jam'] == true) return _inJam;
    final raw = answer['session'];
    if (raw is! Map) return tr('Nothing is playing there.');
    await _list();
    final session = _inSession(raw);
    if (session == null) return _notHere;
    session['at'] = DateTime.now().millisecondsSinceEpoch;
    final taken = await listener.takeSession(session, since: asked);
    // You picked something else meanwhile: that is no failure.
    if (taken == null) return null;
    if (!taken) return tr('Couldn’t play it here right now.');
    // Only once it plays here does the other one go quiet.
    final paused = await _command(peer, 'pause', extra: {'only': ?answer['current']});
    if (paused == null) return tr('Playing here, but the other device couldn’t be paused.');
    if (paused['done'] == false) return tr('Playing here. The other device had moved on, so it was left playing.');
    _playingThere(peer, false);
    return null;
  }

  /// Moves what is playing here to [peer]. Returns an error, or null.
  Future<String?> playThere(PairedDevice peer) async {
    final listener = player;
    if (listener == null) return null;
    if (listener.jamOn) return _inJam;
    await _list();
    final snapshot = listener.sessionSnapshot();
    if (snapshot == null) return tr('Nothing is playing here.');
    final session = _outSession(snapshot);
    if (session == null) return _notHere;
    // Longer than a song may take to start there: given up on sooner, it would
    // then play on both.
    final answer = await _command(peer, 'take', extra: {'session': session}, wait: const Duration(seconds: 60));
    if (answer == null) return _noAnswer;
    if (answer['jam'] == true) return _inJam;
    if (answer['missing'] == true) return _notHere;
    if (answer['ok'] != true) return tr('Couldn’t play it there right now.');
    _playingThere(peer, true);
    if (!await listener.remote('pause', null, only: songKey(snapshot))) {
      return tr('Playing there. This device had moved on, so it was left playing.');
    }
    return null;
  }

  String get _inJam => tr('Not while in a Jam.');

  // ---- talking ----
  String _signature(String key, String text) => Hmac(sha256, utf8.encode(key)).convert(utf8.encode(text)).toString();

  /// The version of the encrypted protocol.
  static const _version = '2';

  void _sign(HttpClientRequest request, PairedDevice peer, List<int> body, [String? given]) {
    final nonce = given ?? _randomHex(16);
    request.headers
      ..set('x-arion-v', _version)
      ..set('x-arion-id', id)
      ..set('x-arion-nonce', nonce)
      ..set('x-arion-sig', _signature(peer.key, '${request.method}\n${request.uri.path}\n$nonce\n${_sha(body)}'));
  }

  /// The answer, if the paired device itself gave one; null otherwise.
  Future<Uint8List?> _send(PairedDevice peer, String method, String path, List<int> body, Duration wait) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    // A device that leaves the network says nothing, and an answer that may
    // take long would be waited for all that time.
    Timer? watch;
    if (wait > const Duration(minutes: 2)) {
      var asking = false, missed = 0;
      watch = Timer.periodic(watchEvery, (_) async {
        if (asking) return;
        asking = true;
        missed = await _isThere(peer) ? 0 : missed + 1;
        asking = false;
        if (missed >= 2) http.close(force: true);
      });
    }
    try {
      final request = await http.openUrl(method, Uri(scheme: 'http', host: peer.host, port: peer.port, path: path));
      final nonce = _randomHex(16);
      final sent = body.isEmpty
          ? body
          : await sealBytes(sealKey(peer.key, 'request\n$method\n$path\n$nonce'), body);
      _sign(request, peer, sent, nonce);
      request.contentLength = sent.length;
      request.add(sent);
      final response = await request.close().timeout(wait);
      final bytes = await response.fold(BytesBuilder(copy: false), (b, chunk) => b..add(chunk)).timeout(wait);
      if (response.statusCode != HttpStatus.ok) return null;
      final salt = response.headers.value('x-arion-salt');
      if (salt == null) {
        // Answered in the clear: an older Arion. It is not listened to.
        peer.outdated = true;
        return null;
      }
      final answer = await unsealBytes(sealKey(peer.key, 'answer\n$nonce\n$salt'), bytes.takeBytes());
      peer.outdated = false;
      _silentSince.remove(peer.id);
      return answer;
    } on SealedException {
      return null;
    } on SocketException {
      _silentSince[peer.id] = DateTime.now();
      return null;
    } on HttpException {
      return null;
    } on TimeoutException {
      _silentSince[peer.id] = DateTime.now();
      return null;
    } finally {
      watch?.cancel();
      http.close(force: true);
    }
  }

  /// When a device last failed to answer, until it does again.
  final _silentSince = <String, DateTime>{};

  /// Whether [peer] answers at all. Not a ping, which waits while the device
  /// reads its music: this path is nothing, and refused at once.
  Future<bool> _isThere(PairedDevice peer) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final request = await http.getUrl(Uri(scheme: 'http', host: peer.host, port: peer.port, path: '/there'));
      await (await request.close().timeout(watchWait)).drain<void>().timeout(watchWait);
      _silentSince.remove(peer.id);
      return true;
    } catch (_) {
      _silentSince[peer.id] = DateTime.now();
      return false;
    } finally {
      http.close(force: true);
    }
  }

  Future<Uint8List?> _get(PairedDevice peer, String path) => _send(peer, 'GET', path, const [], const Duration(seconds: 60));

  Future<Map<String, dynamic>?> _post(PairedDevice peer, String path, Map<String, dynamic> body,
      {Duration wait = const Duration(seconds: 90)}) async {
    final answer = await _send(peer, 'POST', path, utf8.encode(jsonEncode(body)), wait);
    return answer == null ? null : jsonDecode(utf8.decode(answer)) as Map<String, dynamic>;
  }

  /// Fetches files from [peer], opening them as they arrive.
  FileSyncClient _fileClient(PairedDevice peer) => FileSyncClient(
    peer.host,
    peer.port,
    wait: fileWait,
    sign: (request) => _sign(request, peer, const []),
    open: (request, response) {
      final salt = response.headers.value('x-arion-salt');
      if (salt == null) throw const SyncException('Not encrypted');
      final nonce = request.headers.value('x-arion-nonce');
      return unseal(sealKey(peer.key, 'answer\n$nonce\n$salt'), response);
    },
  );

  // ---- answering ----
  final _nonces = <String>{};

  /// What was merged for a device, until it says it has it too.
  final _unacknowledged = <String, (SyncState, Set<String>, String)>{};

  /// Where the listening history here stood when it was last sent to each.
  final _playsSent = <String, int>{};

  Future<Uint8List> _body(HttpRequest request, int limit) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      bytes.add(chunk);
      if (bytes.length > limit) throw const FormatException();
    }
    return bytes.takeBytes();
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.pathSegments.firstOrNull ?? '';
      final from = request.connectionInfo?.remoteAddress.address ?? '';
      if (path == 'pair') {
        await _answerPair(request);
        return;
      }
      if (path == 'pair-confirm') {
        await _confirmPair(request, from);
        return;
      }
      final peer = devices.where((d) => d.id == request.headers.value('x-arion-id')).firstOrNull;
      final nonce = request.headers.value('x-arion-nonce') ?? '';
      final body = await _body(request, peer == null ? 0 : 64 << 20);
      if (peer == null ||
          _nonces.contains(nonce) ||
          request.headers.value('x-arion-sig') !=
              _signature(peer.key, '${request.method}\n${request.uri.path}\n$nonce\n${_sha(body)}')) {
        response.statusCode = HttpStatus.forbidden;
        return;
      }
      // The oldest goes, so a request just seen can't be sent again.
      if (_nonces.length >= 5000) _nonces.remove(_nonces.first);
      _nonces.add(nonce);
      peer
        ..host = from
        ..reachable = true;
      if (request.headers.value('x-arion-v') != _version) {
        // An older Arion would send and read everything in the clear.
        peer.outdated = true;
        response.statusCode = HttpStatus.upgradeRequired;
        _notify();
        return;
      }
      peer.outdated = false;
      final clear = body.isEmpty
          ? body
          : await unsealBytes(sealKey(peer.key, 'request\n${request.method}\n${request.uri.path}\n$nonce'), body);
      final salt = _randomHex(16);
      final answerKey = sealKey(peer.key, 'answer\n$nonce\n$salt');
      final j = clear.isEmpty ? const <String, dynamic>{} : jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
      if (j['port'] case final int port) peer.port = port;

      Future<void> answer(List<int> bytes) async {
        response.headers.set('x-arion-salt', salt);
        response.add(await sealBytes(answerKey, bytes));
      }

      Future<void> json(Object value) => answer(utf8.encode(jsonEncode(value)));

      switch (path) {
        case 'ping':
          final (state, _, _) = await _snapshot(peer.id, copies: false);
          await json({
            'stamp': await _stamp(state),
            'name': name,
            'server': {'box': server.box?.mark, 'left': server.left, 'v': server._libraryVersion, 'works': server._works},
          });
        case 'server':
          final ours = server._for(peer);
          await server._offered(j['server']);
          await json({'server': ours});
        case 'files':
          await _list();
          final files = _handedOut[peer.id] = _files;
          await json([
            for (final (i, f) in files.indexed)
              {'i': i, 'p': f.rel, 's': f.size, 'm': f.modifiedMs, 'sha': f.digest, 'id': _ids![f.abs]},
          ]);
        case 'file':
          final i = int.tryParse(request.uri.pathSegments.last);
          final files = _handedOut[peer.id] ?? _files;
          final source = i != null && i >= _offerBase
              ? _offered.pathOf(i - _offerBase)
              : i != null && i >= 0 && i < files.length
                  ? files[i].abs
                  : null;
          if (source == null) {
            response.statusCode = HttpStatus.notFound;
            return;
          }
          final file = File(source);
          final length = await file.length();
          final range = RegExp(r'^bytes=(\d+)-$').firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
          final start = int.tryParse(range?[1] ?? '') ?? 0;
          if (start > 0 && start < length) {
            response.statusCode = HttpStatus.partialContent;
            response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${length - 1}/$length');
          }
          final skip = start < length ? start : 0;
          response.headers.set('x-arion-salt', salt);
          await response.addStream(seal(answerKey, file.openRead(skip)));
        case 'picture':
          final sha = request.uri.pathSegments.last;
          final found = _pictures.entries.where((e) => e.value == sha).firstOrNull;
          if (found == null) {
            response.statusCode = HttpStatus.notFound;
            return;
          }
          await answer(await File(found.key).readAsBytes());
        case 'have':
          await json({
            'songs': await _offer(
              (j['ids'] as List).whereType<String>().take(200).toList(),
              j['recordings'] is Map ? j['recordings'] as Map : const {},
              j['explicit'] is List ? {...j['explicit'] as List} : const {},
            ),
          });
        case 'fetch':
          await json({'songs': await _fetchFor(j['track'], exact: j['exact'] == true)});
        case 'remote':
          final listener = player;
          final action = j['do'];
          if (listener == null) {
            response.statusCode = HttpStatus.notFound;
            return;
          }
          if (action == 'state') {
            // Asked every second while a remote is open: nothing here to redraw.
            await json({'stamp': _nowStamp, 'now': listener.nowPlaying()});
            return;
          }
          if (!_fresh(j['stamp'])) {
            response.statusCode = HttpStatus.conflict;
            return;
          }
          switch (action) {
            case 'session':
              if (listener.jamOn) {
                await json({'jam': true});
                return;
              }
              await _list();
              final snapshot = listener.sessionSnapshot();
              await json({'session': _outSession(snapshot), 'current': songKey(snapshot)});
            case 'take':
              await _list();
              final session = j['session'] is Map ? _inSession(j['session'] as Map) : null;
              session?['at'] = DateTime.now().millisecondsSinceEpoch;
              await json({
                'ok': session != null && (await listener.takeSession(session) ?? false),
                'missing': session == null,
                'jam': listener.jamOn,
              });
            case 'play' || 'pause' || 'next' || 'previous' || 'seek' || 'volume' || 'shuffle' || 'repeat' || 'like':
              final done = await listener.remote(action as String, j['value'] is num ? j['value'] as num : null,
                  only: j['only'] is String ? j['only'] as String : null);
              await json({'done': done});
            default:
              response.statusCode = HttpStatus.notFound;
          }
        case 'pull':
          await beforePull?.call();
          await _pull(peer);
          await json({});
        case 'sync':
          // Both starting at once: the device with the lower id goes first.
          if (!_ready || busy && id.compareTo(peer.id) < 0) {
            response.statusCode = HttpStatus.conflict;
            return;
          }
          _answering++;
          try {
            final session = _outSession(player?.sessionSnapshot());
            final theirs = (j['state'] as Map).cast<String, Object?>();
            final (merged, applied) = await _merge(peer, (mine, base) => merge3(j['fresh'] == true ? {} : base, mine, theirs));
            await _adopt(j['session']);
            _unacknowledged[peer.id] = (merged, _have, applied);
            await json({'state': merged, 'session': session});
          } finally {
            _answering--;
          }
        case 'history':
          await _list();
          // Ours before theirs is added: they have theirs already.
          final ours = _shared?.toSync(_out);
          if (_shared case final plays?) _playsSent[peer.id] = plays.localChanges;
          _takeHistory(j['history']);
          await json({'history': ?ours});
        case 'logins':
          await logins?.take(j['logins']);
          await json({'logins': ?logins?.toSync()});
        case 'ack':
          String? applied;
          if (_unacknowledged.remove(peer.id) case (final merged, final had, final then)) {
            applied = then;
            if (!await _written()) throw const FileSystemException('The library could not be saved');
            final base = await _base(peer.id);
            base
              ..state = merged
              ..had = had
              ..seen.addAll(_paths.keys);
            await _saveBase(peer.id);
            peer.syncedAt = DateTime.now();
            await _save();
          }
          final (state, _, own) = await _snapshot(peer.id);
          final sent = _playsSent.remove(peer.id);
          final playedSince = sent != null && _shared?.localChanges != sent;
          // Changed since it was merged: a stamp that matches nothing, so the
          // other one comes for it.
          await json({'stamp': playedSince || applied != null && jsonEncode(own) != applied ? '' : await _stamp(state)});
        default:
          response.statusCode = HttpStatus.notFound;
      }
      _notify();
    } catch (e) {
      debugPrint('Could not answer a paired device: $e');
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {
        // The answer has already started.
      }
    } finally {
      try {
        await response.close();
      } catch (_) {
        // The other device already hung up.
      }
    }
  }

  /// Devices that have asked to pair and not yet shown they know the code, by
  /// what they sent.
  final _pairing = <String, (PairedDevice, String, int)>{};

  Future<void> _answerPair(HttpRequest request) async {
    final response = request.response;
    final j = jsonDecode(utf8.decode(await _body(request, 8192))) as Map;
    final code = _token;
    // An earlier Arion would take any answer for a pairing.
    if (_code == null || _guard.locked || j['v'] != 2) {
      response.statusCode = HttpStatus.forbidden;
      return;
    }
    final other = _device(j['id']);
    if (other == id) {
      // This device's own code, typed into itself: [pair] says so.
      response.write(jsonEncode({'id': id}));
      return;
    }
    final theirs = j['public'] as String, theirName = j['name'] as String, port = j['port'] as int;
    final mine = Pairing(code, typing: false);
    final called = name;
    final key = mine.key(theirs, [other, theirName, port, id, called]);
    final from = request.connectionInfo?.remoteAddress.address ?? '';
    if (_pairing.length >= 8) _pairing.remove(_pairing.keys.first);
    _pairing[theirs] = (PairedDevice(other, theirName, key, from, port), key, code);
    response.write(jsonEncode({'id': id, 'name': called, 'public': mine.public}));
  }

  Future<void> _confirmPair(HttpRequest request, String from) async {
    final response = request.response;
    final j = jsonDecode(utf8.decode(await _body(request, 8192))) as Map;
    final asked = _pairing.remove(j['public']);
    if (_code == null ||
        asked == null ||
        asked.$3 != _token ||
        !_guard.admit(correct: j['proof'] == Pairing.proof(asked.$2, 'typing'), from: from)) {
      response.statusCode = HttpStatus.forbidden;
      return;
    }
    // One code pairs one device.
    hideCode();
    _pairing.clear();
    await _add(asked.$1);
    response.write(jsonEncode({'proof': Pairing.proof(asked.$2, 'showing')}));
  }

  Future<void> stop() async {
    uploads.stop();
    _timer?.cancel();
    _announce?.cancel();
    _soon?.cancel();
    _codeTimer?.cancel();
    _udp?.close();
    final server = _server;
    _server = null;
    await server?.close(force: true);
    await _writer.idle;
  }

  @override
  void dispose() {
    _disposed = true;
    user.removeListener(_changedHere);
    settings?.removeListener(_settingsChanged);
    lyrics?.removeListener(_lyricsChanged);
    logins?.archive.removeListener(_settingsChanged);
    unawaited(stop());
    super.dispose();
  }
}

/// The files offered to other devices, each under a number of its own. A
/// number is never given out twice, so a late request for an old offer finds
/// that file or nothing, never another one. Only the newest are kept.
class OfferBook {
  OfferBook({this.capacity = 2000});
  final int capacity;
  final _paths = <int, String>{};
  int _next = 0;

  /// The number the file is offered under.
  int add(String path) {
    if (_paths.length >= capacity) _paths.remove(_paths.keys.first);
    _paths[_next] = path;
    return _next++;
  }

  String? pathOf(int number) => _paths[number];
}
