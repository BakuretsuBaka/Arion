part of 'device_sync.dart';

/// Why the server can't be used right now.
enum ServerProblem {
  unreachable,

  /// Something else answers at that address.
  notArion,
  invite,

  /// The server no longer has (or never had) this library.
  gone,
  full,
  large,

  /// Another of your devices took this one out.
  removed,

  /// Others kept changing things, or the server is in trouble.
  busy;

  String get text => switch (this) {
    unreachable => tr('The server can’t be reached.'),
    notArion => tr('There is no Arion sync server at that address.'),
    invite => tr('That invite code isn’t valid. Each code works only once.'),
    gone => tr('The server doesn’t have your library any more. Your devices still do. To use a server again, disconnect and enter a new invite code.'),
    full => tr('The server has no more room for you.'),
    large => tr('Your library is too large for this server. Whoever runs it can raise “post_max_size” in PHP.'),
    removed => tr('Another of your devices removed this one from the server.'),
    busy => tr('The server had a problem. Arion tries again.'),
  };
}

class ServerException implements Exception {
  const ServerException(this.problem);
  final ServerProblem problem;
}

/// Another device changed it first.
class _Changed implements Exception {
  const _Changed();
}

/// The devices moved to another box, see [ServerSync.removeDevice].
class _Moved implements Exception {
  const _Moved(this.notes);
  final Uint8List notes;
}

/// A library on a server: where it is, and the secret all its devices share.
/// The server is told two hashes of the secret, never the secret.
@visibleForTesting
class ServerBox {
  ServerBox(this.address, this.secret);
  final Uri address;

  /// 16 random bytes, as hex.
  final String secret;

  String _of(String what) => '${Hmac(sha256, utf8.encode(secret)).convert(utf8.encode('arion server|$what'))}';
  late final String id = _of('box'), key = _of('key'), _seal = _of('seal'), mark = _of('mark').substring(0, 16);

  /// What a document is called there; 'p' for pictures, 'd' for the rest.
  String name(String doc) => '${doc.startsWith('picture ') ? 'p' : 'd'}${_of('name|$doc').substring(0, 40)}';

  Map<String, dynamic> toJson() => {'url': '$address', 'secret': secret};
  static ServerBox? from(Object? j) => switch (j) {
    {'url': final String url, 'secret': final String secret} when RegExp(r'^[0-9a-f]{32}$').hasMatch(secret) =>
      switch (readAddress(url)) { final address? => ServerBox(address, secret), _ => null },
    _ => null,
  };

  /// What was typed as an address. Without encryption only a server in your
  /// own network will do.
  static Uri? readAddress(String typed) {
    var text = typed.trim();
    if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
    if (!text.contains('://')) {
      final host = Uri.tryParse('http://$text')?.host ?? '';
      text = '${_private(host) ? 'http' : 'https'}://$text';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && _private(uri.host))) return null;
    final path = uri.path.endsWith('.php') || uri.path.endsWith('/') ? uri.path : '${uri.path}/';
    return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: path);
  }

  static bool _private(String host) {
    if (host == 'localhost' || host.endsWith('.local') || host.endsWith('.lan') || host.endsWith('.home.arpa') || host.endsWith('.fritz.box')) return true;
    final address = InternetAddress.tryParse(host);
    if (address == null) return false;
    if (address.isLoopback || address.isLinkLocal) return true;
    final b = address.rawAddress;
    if (b.length == 16) return b[0] & 0xfe == 0xfc;
    return b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && b[1] & 0xf0 == 16 || b[0] == 100 && b[1] & 0xc0 == 64;
  }

  // Without I, L, O and U, which are read as others or not at all.
  static const _letters = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  static String _check(String secret) {
    final sum = sha256.convert(utf8.encode('arion recovery|$secret')).bytes;
    return _letters[sum[0] & 31] + _letters[sum[1] & 31];
  }

  /// The secret to write down, with two letters that catch typing mistakes.
  String get recoveryCode {
    var number = BigInt.parse(secret, radix: 16);
    var out = '';
    for (var i = 0; i < 26; i++) {
      out = _letters[(number & BigInt.from(31)).toInt()] + out;
      number >>= 5;
    }
    out += _check(secret);
    return [for (var i = 0; i < 28; i += 4) out.substring(i, i + 4)].join('-');
  }

  static String? readRecoveryCode(String typed) {
    final text = typed.toUpperCase().replaceAll(RegExp(r'[\s\-–—]'), '').replaceAll('O', '0').replaceAll(RegExp('[IL]'), '1');
    if (text.length != 28) return null;
    var number = BigInt.zero;
    for (final letter in text.substring(0, 26).split('')) {
      final i = _letters.indexOf(letter);
      if (i < 0) return null;
      number = (number << 5) | BigInt.from(i);
    }
    final secret = number.toRadixString(16).padLeft(32, '0');
    return secret.length == 32 && _check(secret) == text.substring(26) ? secret : null;
  }

  // ---- documents ----
  // A large one is packed beside the interface. Apart from the class: an
  // isolate takes along what is in reach of its code.
  Future<Uint8List> pack(String doc, List<int> plain, {bool zip = true}) => _packDoc(_seal, doc, plain, zip);
  Future<Uint8List> unpack(String doc, Uint8List packed, {bool zip = true}) => _unpackDoc(_seal, doc, packed, zip);
}

const _isolateFrom = 100 * 1000;

Future<Uint8List> _packDoc(String key, String doc, List<int> plain, bool zip) {
  Future<Uint8List> pack() async {
    final salt = _randomHex(16);
    final sealed = await sealBytes(sealKey(key, 'doc\n$doc\n$salt'), zip ? gzip.encode(plain) : plain);
    return Uint8List.fromList([...ascii.encode(salt), ...sealed]);
  }

  return plain.length < _isolateFrom ? pack() : Isolate.run(pack);
}

Future<Uint8List> _unpackDoc(String key, String doc, Uint8List packed, bool zip) {
  Future<Uint8List> unpack() async {
    if (packed.length < 32) throw const SealedException();
    final salt = ascii.decode(packed.sublist(0, 32), allowInvalid: true);
    final plain = await unsealBytes(sealKey(key, 'doc\n$doc\n$salt'), Uint8List.sublistView(packed, 32));
    return zip ? Uint8List.fromList(gzip.decode(plain)) : plain;
  }

  return packed.length < _isolateFrom ? unpack() : Isolate.run(unpack);
}

/// The same whatever order its keys are in: two devices can write one entry
/// in different orders, and would send it back and forth for ever.
String _canon(Object? value) {
  Object? sorted(Object? v) => switch (v) {
    Map() => {for (final k in v.keys.map((k) => '$k').toList()..sort()) k: sorted(v[k])},
    List() => [for (final e in v) sorted(e)],
    _ => v,
  };
  return jsonEncode(sorted(value));
}

typedef ServerDevice = ({String id, String name, String public, DateTime seen});
typedef _Listing = ({int n, int largest, Map<String, ({int v, int age})> docs});

/// Syncs through a server you or a friend runs (server/sync in the repo), for
/// devices that are never on at the same time or in the same place. Each
/// device merges with the copy there as it does with a paired device. The copy
/// is encrypted: the server can't read it.
///
/// Devices on one server leave the library to it while it works, and go on
/// sharing music files over Wi-Fi.
class ServerSync {
  ServerSync._(this._s, this._client);
  final DeviceSyncService _s;
  final http.Client _client;

  static const _id = 'server';
  static const pollEvery = Duration(seconds: 60);
  late final _peer = PairedDevice(_id, '', '', '', 0);

  ServerBox? _box;
  ServerBox? get box => _box;

  ServerProblem? problem;
  DateTime? syncedAt;
  bool _busy = false;
  bool get busy => _busy;

  /// This device's own key pair, for what the others tell it alone.
  String _seed = '';
  String _public = '';

  /// The devices that use the server, this one included.
  List<ServerDevice> devices = const [];
  Map<String, int> _removed = {};

  /// Paired again after it was removed: welcome back.
  final _welcome = <String>{};

  /// The server this device was taken off or disconnected from: it isn't
  /// joined again just because a paired device uses it.
  String? _left;
  String? get left => _left;

  /// Which history of changes the library there belongs to. A copy that was
  /// made anew says nothing about what was removed.
  String? _line;

  /// The number of each document this device has taken in, and what this
  /// device had for it then.
  final _versions = <String, int>{};
  final _sums = <String, String>{};
  int _cleared = 0;

  /// Files with plays there that weren't here when a month was read: it is
  /// read again once one of them is.
  final _owedPlays = <String, List<String>>{};

  /// A server that was asked to take this device in, by its address and the
  /// invite: the answer can get lost after the invite was used up.
  (String, ServerBox)? _joining;

  int get _libraryVersion => _versions['library'] ?? 0;

  /// The library is in good hands there: a paired device that says the same
  /// need not merge it over Wi-Fi as well. Going both ways at different speeds
  /// could bring back what was just removed.
  bool get _works => _box != null && problem == null && (_workedAt?.isAfter(_s._now().subtract(const Duration(minutes: 3))) ?? false);
  DateTime? _workedAt;

  File get _file => File(p.join(_s.directory.path, 'sync_server.json'));

  Future<void> _load() async {
    try {
      final j = await readJsonMap(_file);
      _left = j['left'] as String?;
      _seed = j['seed'] as String? ?? '';
      _public = j['public'] as String? ?? '';
      if (j['joining'] case {'for': final String what, 'box': final Object? box}) {
        if (ServerBox.from(box) case final box?) _joining = (what, box);
      }
      _box = ServerBox.from(j['box']);
      if (_box == null) return;
      _line = j['line'] as String?;
      _cleared = j['cleared'] as int? ?? 0;
      _versions.addAll((j['versions'] as Map? ?? const {}).cast());
      _sums.addAll((j['sums'] as Map? ?? const {}).cast());
      for (final MapEntry(:key, :value) in (j['owedPlays'] as Map? ?? const {}).entries) {
        _owedPlays['$key'] = [...(value as List).cast<String>()];
      }
      if (j['syncedAt'] case final int at) syncedAt = DateTime.fromMillisecondsSinceEpoch(at);
      problem = ServerProblem.values.where((x) => x.name == j['problem']).firstOrNull;
      _takeDevices(j['devices']);
    } catch (_) {
      // None.
    }
  }

  Future<void> _save() => _s._writer.saveLatestJson(_file, {
    'left': ?_left,
    if (_joining case (final what, final box)) 'joining': {'for': what, 'box': box.toJson()},
    if (_seed.isNotEmpty) ...{'seed': _seed, 'public': _public},
    if (_box case final box?) ...{
      'box': box.toJson(),
      'line': ?_line,
      'cleared': _cleared,
      'versions': _versions,
      'sums': _sums,
      if (_owedPlays.isNotEmpty) 'owedPlays': _owedPlays,
      'syncedAt': ?syncedAt?.millisecondsSinceEpoch,
      // Only what lasts.
      if (problem == ServerProblem.gone) 'problem': problem!.name,
      'devices': _devicesJson,
    },
  });

  // ---- talking ----
  Future<http.Response> _call(ServerBox box, String action, {String? name, int? v, List<int> body = const [], String? invite}) async {
    final http.Response answer;
    try {
      answer = await _client.post(
        box.address.replace(queryParameters: {'do': action, 'name': ?name, 'v': ?v?.toString()}),
        headers: {
          'content-type': 'application/octet-stream',
          'user-agent': 'Arion',
          if (action != 'hello') ...{'x-arion-box': box.id, 'x-arion-key': box.key},
          'x-arion-invite': ?invite,
        },
        body: body,
      ).timeout(Duration(seconds: 30 + body.length ~/ 20000));
    } catch (_) {
      throw const ServerException(ServerProblem.unreachable);
    }
    if (answer.headers['x-arion-sync'] != '1') {
      // A web host's own error page, for a moment.
      throw ServerException(answer.statusCode >= 500 || answer.statusCode == 429 ? ServerProblem.unreachable : ServerProblem.notArion);
    }
    switch (answer.statusCode) {
      case 200:
        return answer;
      case 409:
        throw const _Changed();
      case 410:
        throw _Moved(answer.bodyBytes);
      case 403:
        throw const ServerException(ServerProblem.invite);
      case 404 when answer.body == 'box':
        throw const ServerException(ServerProblem.gone);
      case 404:
        // The document: replaced a moment ago.
        throw const _Changed();
      case 413:
        throw const ServerException(ServerProblem.large);
      case 507:
        throw const ServerException(ServerProblem.full);
      default:
        throw const ServerException(ServerProblem.busy);
    }
  }

  Future<_Listing> _list(ServerBox box) async {
    final j = jsonDecode((await _call(box, 'list')).body) as Map;
    return (
      n: j['n'] as int,
      largest: j['largest'] as int,
      docs: {
        for (final MapEntry(:key, :value) in (j['docs'] as Map).entries)
          '$key': (v: (value as Map)['v'] as int, age: value['age'] as int),
      },
    );
  }

  Future<(Uint8List, int)> _getBytes(ServerBox box, String doc) async {
    final answer = await _call(box, 'get', name: box.name(doc));
    return (await box.unpack(doc, answer.bodyBytes, zip: !doc.startsWith('picture ')), int.parse(answer.headers['x-arion-version']!));
  }

  Future<(Map<String, Object?>, int)> _get(ServerBox box, String doc) async {
    final (bytes, v) = await _getBytes(box, doc);
    return ((jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>(), v);
  }

  /// Saves [doc] in place of the one numbered [v], and returns its number.
  Future<int> _put(ServerBox box, String doc, Object json, int v) =>
      _putBytes(box, doc, utf8.encode(jsonEncode(json)), v);

  Future<int> _putBytes(ServerBox box, String doc, List<int> bytes, int v) async =>
      int.parse((await _call(box, 'put', name: box.name(doc), v: v, body: await box.pack(doc, bytes, zip: !doc.startsWith('picture ')))).body);

  // ---- starting and stopping ----
  /// Starts using the server at [address] with an invite code. Returns an
  /// error, or null.
  Future<String?> connect(String address, String invite) async {
    final at = ServerBox.readAddress(address);
    if (at == null) return _badAddress;
    if (invite.trim().isEmpty) return ServerProblem.invite.text;
    final what = _sha(utf8.encode('$at ${invite.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '')}'));
    final box = switch (_joining) {
      (final before, final box) when before == what => box,
      _ => ServerBox(at, _randomHex(16)),
    };
    return _start(box, (box) async {
      _joining = (what, box);
      await _save();
      await _call(box, 'join', invite: invite.trim());
    });
  }

  /// Joins the library on a server with the recovery code another of your
  /// devices showed.
  Future<String?> recover(String address, String code) async {
    final at = ServerBox.readAddress(address);
    if (at == null) return _badAddress;
    final secret = ServerBox.readRecoveryCode(code);
    if (secret == null) return tr('That isn’t a valid recovery code.');
    return _start(ServerBox(at, secret), (box) async {
      try {
        await _list(box);
      } on ServerException catch (e) {
        if (e.problem == ServerProblem.gone) throw const _Changed();
        rethrow;
      }
    });
  }

  static String get _badAddress => tr('That isn’t a valid address. It has to start with https://, unless the server is in your own network.');

  Future<String?> _start(ServerBox box, Future<void> Function(ServerBox box) join) async {
    if (_offline) return tr('Available when Offline mode is off');
    try {
      await _call(box, 'hello');
      await join(box);
    } on ServerException catch (e) {
      return e.problem.text;
    } on _Changed {
      return tr('There is no library for that code on the server.');
    } on _Moved {
      return tr('That recovery code is out of date: a device was removed since. Show the new one on another device.');
    } catch (_) {
      return ServerProblem.notArion.text;
    }
    await _use(box);
    return null;
  }

  Future<void> _use(ServerBox box) async {
    await _forget();
    _box = box;
    _left = _joining = null;
    // What was cleared here earlier is no reason to clear it there.
    _cleared = _s.history?.clearedAt ?? 0;
    // This device's id as well, which was only kept once it was paired.
    await _s._save();
    await _save();
    _s._notify();
    unawaited(sync(force: true));
  }

  Future<void> _forget() async {
    // A round that still runs is for the old one, and sees that it is gone.
    _box = null;
    _dropped = _busy;
    await _clear();
  }

  /// The server was left while a round ran, which may still write down what
  /// it did.
  bool _dropped = false;

  Future<void> _clear() async {
    _line = problem = syncedAt = _workedAt = _history = null;
    _versions.clear();
    _sums.clear();
    _owedPlays.clear();
    devices = const [];
    _removed = {};
    _session = null;
    _sessionAt = 0;
    _noRoom = false;
    _settled = null;
    _s._bases.remove(_id);
    _s._incomplete.remove(_id);
    await _s._deleteBase(_id);
  }

  /// Stops using the server on this device. With [erase], what is there is
  /// deleted, and the other devices can't use it any more either.
  Future<String?> disconnect({bool erase = false}) async {
    final box = _box;
    if (box == null) return null;
    if (erase) {
      try {
        await _call(box, 'erase');
      } on ServerException catch (e) {
        if (e.problem != ServerProblem.gone) return e.problem.text;
      } catch (_) {
        return ServerProblem.busy.text;
      }
    } else if (problem == null) {
      // So that it isn't listed any more. Nothing depends on it.
      try {
        final (j, v) = await _get(box, 'devices');
        (j['devices'] as Map).remove(_s.id);
        await _put(box, 'devices', j, v);
      } catch (_) {}
    }
    await _forget();
    _left = box.mark;
    await _save();
    _s._notify();
    return null;
  }

  /// What a paired device says it uses: taken over, unless this device has a
  /// server or left that one.
  Future<void> _offered(Object? theirs) async {
    final offered = ServerBox.from(theirs);
    if (offered == null || _box != null || offered.mark == _left) return;
    await _use(offered);
  }

  /// What a paired device may know: everything, but not once it was removed.
  /// Nor before this device has heard who was.
  Map<String, dynamic>? _for(PairedDevice peer) =>
      _versions['devices'] == null || _removed.containsKey(peer.id) && !_welcome.contains(peer.id) || problem == ServerProblem.gone ? null : _box?.toJson();

  // ---- syncing ----
  bool get _offline => _s.settings?.offlineMode ?? false;
  DateTime? _nextAt;
  int _failed = 0;

  /// Something changed here: no waiting for the next look.
  void soon({bool library = true}) {
    _nextAt = null;
    if (library) _changes++;
  }

  /// Comparing a large library takes a moment, so it isn't done every minute
  /// for nothing: what [_mark] was when both sides had the same, and when.
  int _changes = 0;
  String? _settled;
  DateTime _settledAt = DateTime(0);

  /// Podcasts and files don't say when they change.
  String get _mark => '$_changes|${_s.lyrics?.choicesRevision}|${_s.library.contentRevision}|${_s._have.length}|${_s.user.linkedSongs.length}|${jsonEncode(_s.podcasts?.syncState())}';

  /// Looks at the server when it is time to, or something changed here.
  Future<void> sync({bool force = false}) async {
    if (_box == null || _busy || _s._disposed || _offline || !_s._ready) return;
    if (!force && (_nextAt?.isAfter(_s._now()) ?? false)) return;
    _nextAt = _s._now().add(pollEvery);
    _busy = true;
    _s._notify();
    try {
      await _round();
      _failed = 0;
      problem = null;
      _workedAt = syncedAt = _s._now();
      await _save();
    } on ServerException catch (e) {
      _trouble(e.problem);
    } catch (e) {
      // An answer that makes no sense, or others who kept changing things.
      debugPrint('Server sync failed: ${e.runtimeType}');
      if (_box != null) _trouble(ServerProblem.busy);
    } finally {
      final dropped = _dropped;
      if (dropped) {
        _dropped = false;
        await _clear();
        _failed = 0;
        _nextAt = null;
        await _save();
      }
      _busy = false;
      _s._notify();
      // Another server was chosen meanwhile.
      if (dropped && _box != null) unawaited(sync(force: true));
    }
  }

  void _trouble(ServerProblem what) {
    if (_box == null) return;
    problem = what;
    // Less and less often, up to every ten minutes.
    _failed++;
    _nextAt = _s._now().add(what == ServerProblem.gone ? const Duration(hours: 1) : pollEvery * min(10, _failed));
    _save().ignore();
  }

  Future<void> _round() async {
    for (var go = 0; ; go++) {
      final box = _box;
      if (box == null) return;
      try {
        final there = await _list(box);
        await _syncDevices(box, there);
        final bare = await _syncLibrary(box, there);
        await _syncSession(box, there);
        await _syncLogins(box, there);
        await _syncHistory(box, there);
        await _tidy(box, there);
        // The rest arrived all the same.
        if (bare != null) throw ServerException(bare);
        return;
      } on _Moved catch (moved) {
        await _follow(box, moved.notes);
      } on _Changed {
        if (go >= 4) rethrow;
        // Others are at it too.
        await Future<void>.delayed(Duration(milliseconds: 50 + Random().nextInt(200 * (go + 1))));
      }
    }
  }

  /// Stops a round whose server was left meanwhile.
  void _still(ServerBox box) {
    if (!identical(_box, box) || _s._disposed) throw const ServerException(ServerProblem.busy);
  }

  Future<ServerProblem?> _syncLibrary(ServerBox box, _Listing there) async {
    final at = there.docs[box.name('library')]?.v;
    final base = await _s._base(_id);
    final known = _versions['library'];
    SyncState hub;
    var line = _line;
    final same = at != null && at == known && base.state.isNotEmpty;
    var v = at ?? 0;
    if (at == null) {
      hub = {};
      base.state = {};
      line = _randomHex(8);
    } else if (same) {
      hub = base.state;
    } else {
      final (j, number) = await _get(box, 'library');
      hub = (j['state'] as Map).cast<String, Object?>();
      line = j['line'] as String;
      v = number;
      // Made anew, or the server was set back to an older copy: what is
      // missing there wasn't removed.
      if (line != _line || v < (known ?? 0)) base.state = {};
    }
    final retry = _s._incomplete[_id];
    final due = retry != null && !_s._now().isBefore(retry);
    final mark = _mark;
    if (same && !due) {
      if (_settled == mark && !_noRoom && !_newFiles(base) && _s._now().difference(_settledAt) < const Duration(minutes: 15)) return null;
      final (mine, _, _) = await _s._snapshot(_id);
      // What is known about a file that has only arrived is still to be taken
      // over, though it is spoken of as had.
      if (!_newFiles(base) && !_s._canStandIn(hub) && _canon(mine) == _canon(hub)) {
        _settled = mark;
        _settledAt = _s._now();
        return _noRoom ? await _sendPictures(box, there, hub) : null;
      }
    }
    _still(box);
    _s._incomplete.remove(_id);
    final (merged, applied) = await _s._merge(_peer, (mine, base) {
      // Left while this waited: nothing of it is taken over any more.
      _still(box);
      return merge3(base, mine, hub);
    });
    _still(box);
    final bare = await _sendPictures(box, there, merged, before: hub);
    // The library first: a copy ahead of it would make what was never written
    // look removed after a crash.
    if (!await _s._written()) throw const FileSystemException('The library could not be saved');
    _still(box);
    final files = _s._have;
    if (at != null) {
      // What was there is taken in. Should somebody else save first now, only
      // what you changed yourself may go before theirs.
      base
        ..state = hub
        ..had = files;
      await _s._saveBase(_id);
      _still(box);
      _line = line;
      _versions['library'] = v;
      await _save();
    }
    if (at == null || _canon(merged) != _canon(hub)) {
      v = await _put(box, 'library', {'line': line, 'state': merged}, v);
    }
    _still(box);
    base
      ..state = merged
      ..had = files
      ..seen.addAll(_s._paths.keys);
    await _s._saveBase(_id);
    _still(box);
    _line = line;
    _versions['library'] = v;
    await _save();
    final (_, _, after) = await _s._snapshot(_id);
    if (jsonEncode(after) != applied) soon();
    return bare;
  }

  /// Whether files have arrived since [base] that were missing then.
  bool _newFiles(_Base base) => !base.had.containsAll(_s._have);

  static Iterable<String> _picturesIn(SyncState state) => {
    for (final key in state.keys)
      if (key.startsWith('pl:') || key.startsWith('cover:') || key.startsWith('albumcover:')) ?DeviceSyncService._pictureIn(state, key),
  };

  /// A cover didn't fit, and when that was last tried.
  bool _noRoom = false;
  DateTime _triedRoom = DateTime(0);

  /// Uploads the covers the others will ask for. One that doesn't fit doesn't
  /// hold up the library; returns what was wrong. An old one that wasn't used
  /// in [before] is sent again: another device may be about to tidy it away.
  Future<ServerProblem?> _sendPictures(ServerBox box, _Listing there, SyncState state, {SyncState? before}) async {
    // Not the same megabytes every minute.
    if (_noRoom && _s._now().difference(_triedRoom) < const Duration(hours: 1)) return ServerProblem.full;
    _noRoom = false;
    final used = before == null ? null : {..._picturesIn(before)};
    for (final sha in _picturesIn(state)) {
      final known = there.docs[box.name('picture $sha')];
      if (known != null && (used == null || used.contains(sha) || known.age < 86400)) continue;
      final path = _s._pictures.entries.where((e) => e.value == sha).firstOrNull?.key;
      if (path == null) continue;
      try {
        final bytes = await File(path).readAsBytes();
        if (_sha(bytes) != sha || bytes.length + 1000 > there.largest) continue;
        await _putBytes(box, 'picture $sha', bytes, known?.v ?? 0);
      } on _Changed {
        // Tidied away just now: looked at anew.
        if (known != null) rethrow;
        // Another device brought it.
      } on FileSystemException {
        // Gone again.
      } on ServerException catch (e) {
        if (e.problem != ServerProblem.full) rethrow;
        _noRoom = true;
        _triedRoom = _s._now();
        return e.problem;
      }
    }
    return null;
  }

  Future<Uint8List?> _picture(String sha) async {
    final box = _box;
    if (box == null) return null;
    try {
      final (bytes, _) = await _getBytes(box, 'picture $sha');
      return _sha(bytes) == sha ? bytes : null;
    } on _Changed {
      return null; // Not there yet.
    }
  }

  // ---- where you left off ----
  int _sessionAt = 0;
  String? _session;
  DateTime _sessionSent = DateTime(0);

  Future<void> _syncSession(ServerBox box, _Listing there) async {
    final player = _s.player;
    if (player == null) return;
    var v = there.docs[box.name('session')]?.v ?? 0;
    if (v != 0 && v != _versions['session']) {
      final (j, number) = await _get(box, 'session');
      v = number;
      _still(box);
      await _s._adopt(j['session']);
      _sessionAt = (j['session'] as Map)['at'] as int? ?? 0;
      _versions['session'] = v;
    }
    final mine = _s._outSession(player.sessionSnapshot());
    final at = mine?['at'] as int? ?? 0;
    if (mine == null || at <= _sessionAt) return;
    // The seconds passing while a song plays are sent now and then only.
    final mark = _sha(utf8.encode(_canon({...mine, 'at': 0, if (player.playing) 'positionMs': 'on'})));
    if (mark == _session && (!player.playing || _s._now().difference(_sessionSent) < const Duration(minutes: 5))) return;
    _versions['session'] = await _put(box, 'session', {'session': mine}, v);
    _sessionAt = at;
    _session = mark;
    _sessionSent = _s._now();
  }

  Future<void> _syncLogins(ServerBox box, _Listing there) async {
    final logins = _s.logins;
    if (logins == null || !(_s.settings?.syncSettings ?? false)) return;
    final at = there.docs[box.name('logins')]?.v ?? 0;
    if (at == (_versions['logins'] ?? 0) && _sums['logins'] == logins.mark) return;
    final (theirs, v) = at == 0 ? (<String, Object?>{}, 0) : await _get(box, 'logins');
    _still(box);
    await logins.take(theirs);
    // Of what is sent: a login made while it is on its way is still to go.
    final mark = logins.mark;
    final merged = {...theirs};
    for (final MapEntry(:key, :value) in logins.toSync().entries) {
      if (value is Map && (value['at'] as int) > ((theirs[key] as Map?)?['at'] as int? ?? -1)) merged[key] = value;
    }
    _versions['logins'] = _canon(merged) == _canon(theirs) ? v : await _put(box, 'logins', merged, v);
    _still(box);
    _sums['logins'] = mark;
  }

  // ---- listening history ----
  /// What both sides had when nothing was left to do.
  String? _history;

  static String _month(int at) => DateTime.fromMillisecondsSinceEpoch(at, isUtc: true).toIso8601String().substring(0, 7);

  /// The months there can be plays from, and the year before for tidying up.
  (List<String>, List<String>) get _months {
    final year = _s._now().toUtc().year;
    List<String> of(int y) => [for (var m = 1; m <= 12; m++) '$y-${'$m'.padLeft(2, '0')}'];
    // New Year comes earlier in some places.
    return ([...of(year - 1), ...of(year), '${year + 1}-01'], of(year - 2));
  }

  Map<String, Map<String, Object?>> _byMonth(ListeningHistory history) {
    final all = history.toSync(_s._out);
    final tracks = all['tracks'] as Map;
    final out = <String, Map<String, Object?>>{};
    for (final play in all['plays'] as List) {
      final month = out[_month((play as List)[1] as int)] ??= {'tracks': <String, Object?>{}, 'plays': <Object?>[]};
      (month['plays'] as List).add(play);
      if (tracks[play[0]] case final track?) (month['tracks'] as Map)[play[0]] = track;
    }
    return out;
  }

  bool _fileHere(String sent) => switch (_s._in(sent)) { final id? => _s.library.byId(id) != null, _ => false };

  /// A month at a time, so that a song played now doesn't send two years.
  Future<void> _syncHistory(ServerBox box, _Listing there) async {
    final history = _s._shared;
    if (history == null) return;
    final cleared = history.clearedAt > _cleared ? history.clearedAt : 0;
    final (months, old) = _months;
    String mark() => '${history.syncMark}|${[for (final m in months) there.docs[box.name('plays $m')]?.v].join(',')}';
    final arrived = {
      for (final MapEntry(key: doc, value: files) in _owedPlays.entries)
        if (files.any((file) => _fileHere(file))) doc,
    };
    if (cleared == 0 && arrived.isEmpty && _history == mark()) return;
    await _s._list();
    final changes = history.localChanges;
    final mine = _byMonth(history);
    final touched = <String, int>{};
    for (final month in months) {
      final doc = 'plays $month';
      final at = there.docs[box.name(doc)]?.v ?? 0;
      final here = mine[month];
      if (at == 0 && here == null) continue;
      final wipe = cleared != 0 && at != 0;
      if (!wipe && !arrived.contains(doc) && at == (_versions[doc] ?? 0) && _sums[doc] == _sha(utf8.encode(_canon(here)))) continue;
      final (theirs, number) = at == 0 ? (<String, Object?>{'tracks': const {}, 'plays': const []}, 0) : await _get(box, doc);
      _still(box);
      _s._takeHistory(theirs);
      final owed = {
        for (final play in theirs['plays'] as List? ?? const [])
          if (play case [final String id, ...] when id.startsWith('file:') && !_fileHere(id)) id,
      };
      owed.isEmpty ? _owedPlays.remove(doc) : _owedPlays[doc] = [...owed];
      final merged = addPlays(theirs, here, after: cleared);
      touched[doc] = _canon(merged) == _canon(theirs) ? number : await _put(box, doc, merged, number);
    }
    _still(box);
    final after = _byMonth(history);
    for (final MapEntry(key: doc, value: v) in touched.entries) {
      _versions[doc] = v;
      // Played meanwhile: not sent yet.
      if (history.localChanges == changes) {
        _sums[doc] = _sha(utf8.encode(_canon(after[doc.substring(6)])));
      } else {
        _sums.remove(doc);
      }
    }
    if (cleared != 0) _cleared = cleared;
    if (touched.isEmpty && history.localChanges == changes) _history = mark();
    for (final month in old) {
      if (there.docs[box.name('plays $month')] case final doc?) await _call(box, 'delete', name: box.name('plays $month'), v: doc.v);
    }
  }

  /// The plays of both, each once: by its time, as one song can go by another
  /// name on each device. Those from before [after] are left out.
  @visibleForTesting
  static Map<String, Object?> addPlays(Map<String, Object?> theirs, Map<String, Object?>? mine, {int after = 0}) {
    final tracks = <String, Object?>{...?(theirs['tracks'] as Map?)?.cast<String, Object?>()};
    final plays = <List<Object?>>[
      for (final play in theirs['plays'] as List? ?? const [])
        if (play case [String _, final int at, ...] when at > after) [...play],
    ];
    final at = <int, List<List<Object?>>>{};
    for (final play in plays) {
      (at[play[1] as int] ??= []).add(play);
    }
    final more = (mine?['tracks'] as Map?) ?? const {};
    String? title(Map from, Object? id) => switch (from[id]) { {'title': final String t} => t.toLowerCase(), _ => null };
    for (final play in (mine?['plays'] as List? ?? const []).cast<List>()) {
      final id = play[0] as String, when = play[1] as int;
      if (when <= after) continue;
      final there = at[when]?.where((p) {
        final other = p[0] as String;
        return other == id || other.startsWith('file:') || id.startsWith('file:') || title(tracks, other) == title(more, id);
      }).firstOrNull;
      if (there == null) {
        final added = <Object?>[...play];
        plays.add(added);
        (at[when] ??= []).add(added);
        if (more[id] case final track?) tracks[id] ??= track;
      } else if (play.length > 2 && (play[2] as int) > (there.length > 2 ? there[2] as int : 0)) {
        there.length > 2 ? there[2] = play[2] : there.add(play[2]);
      }
    }
    plays.sort((a, b) => (a[1] as int).compareTo(b[1] as int));
    final used = {for (final play in plays) play[0]};
    return {'tracks': {for (final MapEntry(:key, :value) in tracks.entries) if (used.contains(key)) key: value}, 'plays': plays};
  }

  /// Deletes covers nothing uses any more. Not new ones: another device may be
  /// about to say what they are for.
  Future<void> _tidy(ServerBox box, _Listing there) async {
    final base = await _s._base(_id);
    if (_versions['library'] == null || base.state.isEmpty) return;
    final used = {for (final sha in _picturesIn(base.state)) box.name('picture $sha')};
    for (final MapEntry(key: name, value: doc) in there.docs.entries) {
      if (name.startsWith('p') && doc.age > 3 * 86400 && !used.contains(name)) await _call(box, 'delete', name: name, v: doc.v);
    }
  }

  // ---- devices ----
  Map<String, Object?> get _devicesJson => {
    'devices': {for (final d in devices) d.id: {'name': d.name, 'public': d.public, 'seen': d.seen.millisecondsSinceEpoch}},
    'removed': _removed,
  };

  void _takeDevices(Object? j) {
    if (j is! Map) return;
    devices = [
      for (final MapEntry(:key, :value) in (j['devices'] as Map).entries)
        if (value case {'name': final String name, 'public': final String public, 'seen': final int seen})
          (id: '$key', name: name, public: public, seen: DateTime.fromMillisecondsSinceEpoch(seen)),
    ]..sort((a, b) => b.seen.compareTo(a.seen));
    _removed = {for (final MapEntry(:key, :value) in (j['removed'] as Map? ?? const {}).entries) '$key': value as int};
  }

  Future<SimpleKeyPair> _keys() async {
    if (_seed.isEmpty) _seed = _randomHex(32);
    final pair = await X25519().newKeyPairFromSeed(_bytes(_seed));
    _public = _hex((await pair.extractPublicKey()).bytes);
    return pair;
  }

  static List<int> _bytes(String hex) => [for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
  static String _hex(List<int> bytes) => [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();

  Future<void> _syncDevices(ServerBox box, _Listing there) async {
    final at = there.docs[box.name('devices')]?.v ?? 0;
    if (_public.isEmpty) await _keys();
    bool fine() {
      final me = devices.where((d) => d.id == _s.id).firstOrNull;
      return me != null && me.name == _s.name && me.public == _public && _s._now().difference(me.seen) < const Duration(hours: 6) &&
          !_removed.containsKey(_s.id) && !_removed.keys.any(_welcome.contains);
    }

    if (at != 0 && at == _versions['devices'] && fine()) return;
    var v = at;
    if (at == 0) {
      devices = const [];
    } else {
      final (j, number) = await _get(box, 'devices');
      _still(box);
      v = number;
      _takeDevices(j);
    }
    if (!fine()) {
      _removed.removeWhere((id, _) => id == _s.id || _welcome.contains(id));
      devices = [(id: _s.id, name: _s.name, public: _public, seen: _s._now()), ...devices.where((d) => d.id != _s.id)];
      v = await _put(box, 'devices', _devicesJson, v);
    }
    _still(box);
    _welcome.clear();
    _versions['devices'] = v;
    // One you removed elsewhere, perhaps because it is lost, is no longer
    // trusted on Wi-Fi either.
    for (final peer in [..._s.devices]) {
      if (_removed.containsKey(peer.id)) await _s.remove(peer);
    }
  }

  /// Takes a device out. It knows the secret, so the others get a new one: the
  /// library moves to a new box, and each remaining device finds a note in the
  /// old one that only it can read. Returns an error, or null.
  Future<String?> removeDevice(String id) async {
    while (_busy) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (_box == null || id == _s.id) return null;
    if (_offline) return tr('Available when Offline mode is off');
    _busy = true;
    _s._notify();
    try {
      for (var go = 0; ; go++) {
        final old = _box;
        if (old == null) return null;
        try {
          await _move(old, id);
          break;
        } on _Moved catch (moved) {
          // Another device took one out at the same time, and was first.
          await _follow(old, moved.notes);
        } on _Changed {
          if (go >= 4) rethrow;
        }
      }
    } on ServerException catch (e) {
      return e.problem.text;
    } catch (_) {
      return ServerProblem.busy.text;
    } finally {
      if (_dropped) {
        _dropped = false;
        await _clear();
      }
      _busy = false;
      _s._notify();
    }
    for (final peer in [..._s.devices]) {
      if (peer.id == id) await _s.remove(peer);
    }
    unawaited(sync(force: true));
    return null;
  }

  Future<void> _move(ServerBox old, String id) async {
    final first = await _list(old);
    if (first.docs.containsKey(old.name('devices'))) {
      _takeDevices((await _get(old, 'devices')).$1);
      // Another device has just done it.
      if (_removed.containsKey(id) && !devices.any((d) => d.id == id)) return;
    }
    final next = ServerBox(old.address, _randomHex(16));
    // Says nothing about the device to the server.
    final by = old._of('by|${_s.id}');
    final n = int.parse((await _call(old, 'sibling', body: utf8.encode(jsonEncode({'box': next.id, 'key': next.key, 'by': by})))).body);
    final there = await _list(old);
    Future<void> fill(Future<int> Function() put) async {
      try {
        await put();
      } on ServerException catch (e) {
        // Another device was done first, which did away with this box.
        if (e.problem == ServerProblem.gone) throw const _Changed();
        rethrow;
      }
    }

    final (months, _) = _months;
    final docs = ['library', 'session', 'logins', for (final m in months) 'plays $m'];
    for (final doc in docs) {
      if (!there.docs.containsKey(old.name(doc))) continue;
      final (bytes, _) = await _getBytes(old, doc);
      await fill(() => _putBytes(next, doc, bytes, 0));
      if (doc != 'library') continue;
      for (final sha in _picturesIn(((jsonDecode(utf8.decode(bytes)) as Map)['state'] as Map).cast())) {
        if (!there.docs.containsKey(old.name('picture $sha'))) continue;
        final (picture, _) = await _getBytes(old, 'picture $sha');
        await fill(() => _putBytes(next, 'picture $sha', picture, 0));
      }
    }
    if (there.docs.containsKey(old.name('devices'))) _takeDevices((await _get(old, 'devices')).$1);
    final stay = devices.where((d) => d.id != id).toList();
    await fill(() => _put(next, 'devices', {
      'devices': {for (final d in stay) d.id: {'name': d.name, 'public': d.public, 'seen': d.seen.millisecondsSinceEpoch}},
      'removed': {..._removed, id: _s._now().millisecondsSinceEpoch},
    }, 0));
    final pair = await _keys();
    final notes = {
      'from': _public,
      'to': {
        // This device too: the answer to the last step can get lost.
        for (final d in stay) d.id: base64.encode(await sealBytes(sealKey(await _between(pair, d.public), 'move\n${old.id}'), utf8.encode(next.secret))),
      },
    };
    final sealed = jsonEncode({'notes': base64.encode(await old.pack('notes', utf8.encode(jsonEncode(notes)))), 'by': by, 'next': _sha(utf8.encode(next.id))});
    // Refused if somebody saved something meanwhile, which would be left
    // behind: then all over again.
    await _call(old, 'close', v: n, body: utf8.encode(sealed));
    _still(old);
    await _switch(next);
  }

  Future<String> _between(SimpleKeyPair mine, String theirs) async {
    final shared = await X25519().sharedSecretKey(keyPair: mine, remotePublicKey: SimplePublicKey(_bytes(theirs), type: KeyPairType.x25519));
    return _hex(await shared.extractBytes());
  }

  /// The same library in another box: what was merged last still holds.
  Future<void> _switch(ServerBox next) async {
    _box = next;
    _versions.clear();
    _sums.clear();
    _owedPlays.clear();
    _history = null;
    await _save();
  }

  /// Goes where the others went, if they left this device a note.
  Future<void> _follow(ServerBox old, Uint8List body) async {
    _still(old);
    final packed = base64.decode((jsonDecode(utf8.decode(body)) as Map)['notes'] as String);
    final notes = jsonDecode(utf8.decode(await old.unpack('notes', packed))) as Map;
    final note = (notes['to'] as Map)[_s.id];
    if (note == null) {
      await _forget();
      _dropped = false;
      _left = old.mark;
      problem = ServerProblem.removed;
      await _save();
      throw const ServerException(ServerProblem.removed);
    }
    final key = await _between(await _keys(), notes['from'] as String);
    final secret = utf8.decode(await unsealBytes(sealKey(key, 'move\n${old.id}'), base64.decode(note as String)));
    final next = ServerBox.from({'url': '${old.address}', 'secret': secret});
    if (next == null) throw const FormatException();
    await _switch(next);
  }
}
