import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../sources/source.dart';
import 'wrong_code_guard.dart';
import '../core/errors.dart';

/// A Jam like Spotify's: one device plays, everyone nearby (same Wi-Fi or the
/// host's hotspot) joins it with a code, searches and adds songs to the shared
/// queue. No server is involved: the host runs a tiny WebSocket server and the
/// guests talk to it directly. Guests only ever receive titles and covers, and
/// can only add songs the host's own search returned, never files or links.

enum JamRole { off, host, guest }

/// What a Jam needs from the player (the real one is [PlayerService]).
abstract interface class JamPlayer implements Listenable {
  Track? get current;
  bool get playing;
  int get index;
  int get queueLength;
  List<Track> get queue;
  List<Track> get upNext;
  Future<void> playQueue(List<Track> tracks);
  void addToQueue(Track t);
  void removeAt(int i);
  Future<void> next();
}

const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// The code guests type: the host's IPv4 address, port and a secret, as 13
/// letters and digits ("K3QF-9T2M-0AB7-C").
String encodeJamCode(List<int> ip, int port, int token) {
  assert(ip.length == 4);
  var n = BigInt.zero;
  for (final b in [...ip, port >> 8 & 255, port & 255, token >> 8 & 255, token & 255]) {
    n = (n << 8) | BigInt.from(b);
  }
  final s = StringBuffer();
  final mask = BigInt.from(31);
  for (var i = 12; i >= 0; i--) {
    s.write(_alphabet[((n >> (i * 5)) & mask).toInt()]);
  }
  final t = s.toString();
  return '${t.substring(0, 4)}-${t.substring(4, 8)}-${t.substring(8, 12)}-${t.substring(12)}';
}

class JamAddress {
  const JamAddress(this.host, this.port, this.token);
  final String host;
  final int port;
  final int token;

  Uri get uri => Uri(scheme: 'ws', host: host, port: port, path: '/jam', queryParameters: {'k': '$token'});
}

/// Reads a code typed by a guest (case, spaces, dashes and look-alike letters
/// are forgiven). Null when it isn't a valid code.
JamAddress? decodeJamCode(String text) {
  final c = text.toUpperCase().replaceAll(RegExp(r'[\s-]'), '').replaceAll('O', '0').replaceAll('I', '1').replaceAll('L', '1');
  if (c.length != 13) return null;
  var n = BigInt.zero;
  for (final ch in c.split('')) {
    final v = _alphabet.indexOf(ch);
    if (v < 0) return null;
    n = (n << 5) | BigInt.from(v);
  }
  if (n >> 64 != BigInt.zero) return null;
  final b = [for (var i = 7; i >= 0; i--) ((n >> (i * 8)) & BigInt.from(255)).toInt()];
  final port = b[4] << 8 | b[5];
  if (port == 0) return null;
  return JamAddress('${b[0]}.${b[1]}.${b[2]}.${b[3]}', port, b[6] << 8 | b[7]);
}

/// What a guest sees of a song.
class JamTrack {
  const JamTrack({required this.id, required this.title, required this.artist, this.artUrl, this.durationMs});

  final String id;
  final String title;
  final String artist;
  final String? artUrl;
  final int? durationMs;

  factory JamTrack.of(Track t) => JamTrack(
        id: t.id,
        title: t.title,
        artist: t.artist,
        artUrl: t.artUrl != null && t.artUrl!.startsWith('http') ? t.artUrl : null,
        durationMs: t.duration?.inMilliseconds,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        if (artUrl != null) 'art': artUrl,
        if (durationMs != null) 'ms': durationMs,
      };

  static JamTrack? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], title = j['title'];
    if (id is! String || title is! String) return null;
    final art = j['art'];
    return JamTrack(
      id: id,
      title: title,
      artist: j['artist'] is String ? j['artist'] as String : '',
      artUrl: art is String && art.startsWith('http') ? art : null,
      durationMs: j['ms'] is int ? j['ms'] as int : null,
    );
  }
}

class _Peer {
  _Peer(this.id, this.socket);
  final int id;
  final WebSocket socket;
  String name = '';
  bool joined = false;
}

/// IPv4 addresses of this device that others on the same network can reach,
/// most likely first (Wi-Fi, then a hotspot, then the rest).
class LocalAddress {
  const LocalAddress(this.interfaceName, this.ip);
  final String interfaceName;
  final List<int> ip;
  String get text => ip.join('.');
}

bool _isPrivate(List<int> a) =>
    a[0] == 10 || (a[0] == 172 && a[1] >= 16 && a[1] <= 31) || (a[0] == 192 && a[1] == 168) || (a[0] == 100 && a[1] >= 64 && a[1] <= 127);

Future<List<LocalAddress>> localAddresses() async {
  final out = <LocalAddress>[];
  try {
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in i.addresses) {
        final raw = a.rawAddress;
        if (raw.length == 4 && !a.isLoopback && _isPrivate(raw)) out.add(LocalAddress(i.name, raw.toList()));
      }
    }
  } catch (e) {
    debugPrint('Could not list network addresses: $e');
  }
  int rank(LocalAddress a) {
    final n = a.interfaceName.toLowerCase();
    if (n.contains('wlan') || n.contains('wi-fi') || n.contains('wifi') || n == 'en0') return 0;
    if (n.contains('ap') || n.contains('swlan') || n.contains('bridge')) return 1;
    return 2;
  }

  out.sort((a, b) => rank(a).compareTo(rank(b)));
  return out;
}

class JamService extends ChangeNotifier {
  JamService(this.player, this.sources, {Future<List<LocalAddress>> Function()? findAddresses})
      : _findAddresses = findAddresses ?? localAddresses;

  final Future<List<LocalAddress>> Function() _findAddresses;

  final JamPlayer player;
  final List<OnlineSource> sources;

  JamRole role = JamRole.off;

  /// One-time message for the page ("The host ended the Jam", …).
  String? notice;

  // ---- host ----
  static const maxGuests = 12;

  /// Connections that haven't said hello yet; more are refused.
  static const maxWaiting = 4;
  HttpServer? _server;
  WrongCodeGuard _guard = WrongCodeGuard();
  int _token = 0;
  int _port = 0;
  List<LocalAddress> addresses = const [];
  LocalAddress? address;
  final Map<int, _Peer> _peers = {};
  int _nextPeer = 1;
  final Map<String, Track> _found = {};
  final Map<String, int> _addedBy = {};
  String _lastKey = '';
  Timer? _push;

  /// Guests may skip the current song (host's setting).
  bool allowSkip = true;

  String? get code => role == JamRole.host && address != null ? encodeJamCode(address!.ip, _port, _token) : null;
  List<String> get guestNames => [for (final p in _peers.values) if (p.joined) p.name];
  List<(int, String)> get guests => [for (final p in _peers.values) if (p.joined) (p.id, p.name)];

  // ---- guest ----
  WebSocket? _ws;
  int _req = 0;
  final Map<int, Completer<List<JamTrack>>> _pending = {};
  JamTrack? nowPlaying;
  bool playing = false;
  List<JamTrack> upNext = const [];
  int moreCount = 0;
  List<String> others = const [];
  bool hostAllowsSkip = true;
  Set<String> mine = {};

  bool get active => role != JamRole.off;

  // ======================= host =======================

  Future<String?> startHosting() async {
    if (active) return null;
    addresses = await _findAddresses();
    if (addresses.isEmpty) {
      return tr('Connect to Wi-Fi, or turn on your hotspot, so others can join.');
    }
    try {
      _token = Random.secure().nextInt(65536);
      _guard = WrongCodeGuard();
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    } catch (e) {
      return tr('Could not start the Jam: {0}', [friendlyError(e)]);
    }
    _port = _server!.port;
    address = addresses.first;
    role = JamRole.host;
    _lastKey = '';
    _server!.listen(_onRequest, onError: (_) {});
    player.addListener(_onPlayer);
    notifyListeners();
    return null;
  }

  void selectAddress(LocalAddress a) {
    address = a;
    notifyListeners();
  }

  Future<void> _onRequest(HttpRequest req) async {
    try {
      final joined = _peers.values.where((p) => p.joined).length;
      final full = joined >= maxGuests || _peers.length - joined >= maxWaiting;
      if (req.uri.path != '/jam' ||
          !WebSocketTransformer.isUpgradeRequest(req) ||
          !_guard.admit(
            correct: req.uri.queryParameters['k'] == '$_token',
            from: req.connectionInfo?.remoteAddress.address ?? '',
          ) ||
          full) {
        req.response.statusCode = full ? HttpStatus.serviceUnavailable : HttpStatus.forbidden;
        await req.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(req);
      socket.pingInterval = const Duration(seconds: 15);
      final peer = _Peer(_nextPeer++, socket);
      _peers[peer.id] = peer;
      // A connection that never says hello would hold a guest's place.
      Timer(const Duration(seconds: 5), () {
        if (!peer.joined) _drop(peer);
      });
      socket.listen(
        (data) => _onGuestMessage(peer, data),
        onDone: () => _drop(peer),
        onError: (_) => _drop(peer),
        cancelOnError: true,
      );
    } catch (_) {
      // The guest left while joining.
    }
  }

  void _drop(_Peer p) {
    if (_peers.remove(p.id) != null) {
      try {
        p.socket.close();
      } catch (_) {
        // Already closed.
      }
      if (role == JamRole.host) {
        _lastKey = '';
        notifyListeners();
        _sendAll();
      }
    }
  }

  void kick(int id) {
    final p = _peers[id];
    if (p == null) return;
    _send(p, {'t': 'kicked'});
    _drop(p);
  }

  void _send(_Peer p, Map<String, dynamic> m) {
    try {
      p.socket.add(jsonEncode(m));
    } catch (_) {
      // The guest is gone; _drop cleans up.
    }
  }

  Map<String, dynamic> _state(_Peer p) {
    final up = player.upNext;
    return {
      't': 'state',
      'you': p.id,
      'playing': player.playing,
      if (player.current != null) 'now': JamTrack.of(player.current!).toJson(),
      'up': [for (final t in up.take(40)) JamTrack.of(t).toJson()],
      'more': max(0, up.length - 40),
      'guests': [for (final q in _peers.values) if (q.joined) q.name],
      'skip': allowSkip,
      'mine': [for (final e in _addedBy.entries) if (e.value == p.id) e.key],
    };
  }

  void _sendAll() {
    for (final p in _peers.values.where((p) => p.joined)) {
      _send(p, _state(p));
    }
  }

  void _onPlayer() {
    if (role != JamRole.host || _peers.isEmpty) return;
    final key = '${player.current?.id}|${player.playing}|${player.index}|${player.queueLength}';
    if (key == _lastKey) return;
    _lastKey = key;
    _push?.cancel();
    _push = Timer(const Duration(milliseconds: 200), _sendAll);
  }

  void setAllowSkip(bool v) {
    allowSkip = v;
    notifyListeners();
    _sendAll();
  }

  Future<void> _onGuestMessage(_Peer p, dynamic data) async {
    if (data is! String || data.length > 2000) return;
    final Map<String, dynamic> m;
    try {
      final j = jsonDecode(data);
      if (j is! Map<String, dynamic>) return;
      m = j;
    } catch (_) {
      return;
    }
    switch (m['t']) {
      case 'hello':
        if (p.joined) return;
        var name = (m['name'] is String ? m['name'] as String : '').trim();
        name = String.fromCharCodes(name.runes.take(24));
        p.name = name.isEmpty ? tr('Guest {0}', ['${p.id}']) : name;
        p.joined = true;
        notifyListeners();
        _lastKey = '';
        _sendAll();
      case 'search':
        if (!p.joined) return;
        final id = m['id'];
        final q = (m['q'] is String ? m['q'] as String : '').trim();
        if (id is! int || q.isEmpty || q.length > 120) return;
        final found = await _search(q);
        _send(p, {'t': 'results', 'id': id, 'items': [for (final t in found) JamTrack.of(t).toJson()]});
      case 'add':
        if (!p.joined) return;
        final t = _found[m['id']];
        if (t == null) return;
        _addedBy[t.id] = p.id;
        if (player.current == null) {
          await player.playQueue([t]);
        } else {
          player.addToQueue(t);
        }
        _lastKey = '';
        _onPlayer();
      case 'skip':
        if (p.joined && allowSkip) await player.next();
      case 'remove':
        final id = m['id'];
        if (!p.joined || id is! String || _addedBy[id] != p.id) return;
        final q = player.queue;
        for (var i = q.length - 1; i > player.index; i--) {
          if (q[i].id == id) {
            player.removeAt(i);
            _addedBy.remove(id);
            break;
          }
        }
    }
  }

  /// Songs for a guest's search: a few of the best from each of the main
  /// sources, mixed. Only these can be added, which is what keeps guests from
  /// making the host open anything else.
  Future<List<Track>> _search(String q) async {
    final chosen = [for (final id in const ['youtube', 'saavn', 'musify']) ...sources.where((s) => s.id == id)];
    final lists = await Future.wait(chosen.map((s) async {
      try {
        final r = await s.search(q).timeout(const Duration(seconds: 12));
        return [for (final x in r) if (x.kind == ResultKind.track && x.track != null && x.track!.isPlayable) x.track!];
      } catch (_) {
        return <Track>[];
      }
    }));
    final out = <Track>[];
    final seen = <String>{};
    for (var i = 0; out.length < 30; i++) {
      var any = false;
      for (final l in lists) {
        if (i < l.length) {
          any = true;
          if (seen.add(l[i].id)) out.add(l[i]);
        }
      }
      if (!any) break;
    }
    for (final t in out) {
      _found.remove(t.id);
      _found[t.id] = t;
    }
    while (_found.length > 300) {
      _found.remove(_found.keys.first);
    }
    return out;
  }

  // ======================= guest =======================

  /// Joins a Jam. Returns an error message, or null when it worked.
  Future<String?> join(String codeText, String name) async {
    if (active) return null;
    final a = decodeJamCode(codeText);
    if (a == null) return tr('That code doesn’t look right. It has 13 letters and digits.');
    WebSocket ws;
    try {
      ws = await WebSocket.connect(a.uri.toString()).timeout(const Duration(seconds: 6));
    } catch (_) {
      return tr('Couldn’t reach the host. Both devices need to be on the same Wi-Fi, or you on the host’s hotspot.');
    }
    ws.pingInterval = const Duration(seconds: 15);
    _ws = ws;
    nowPlaying = null;
    playing = false;
    upNext = const [];
    moreCount = 0;
    others = const [];
    mine = {};
    notice = null;
    final first = Completer<String?>();
    ws.listen(
      (data) {
        if (_onHostMessage(data) && !first.isCompleted) first.complete(null);
      },
      onDone: () {
        if (!first.isCompleted) first.complete(tr('The host closed the connection.'));
        _guestEnded(tr('The Jam has ended.'));
      },
      onError: (_) {},
      cancelOnError: true,
    );
    ws.add(jsonEncode({'t': 'hello', 'name': name.trim()}));
    final err = await first.future.timeout(const Duration(seconds: 6), onTimeout: () => tr('The host didn’t answer.'));
    if (err != null) {
      _closeGuest();
      return err;
    }
    role = JamRole.guest;
    notifyListeners();
    return null;
  }

  bool _onHostMessage(dynamic data) {
    if (data is! String) return false;
    final Map<String, dynamic> m;
    try {
      final j = jsonDecode(data);
      if (j is! Map<String, dynamic>) return false;
      m = j;
    } catch (_) {
      return false;
    }
    switch (m['t']) {
      case 'state':
        playing = m['playing'] == true;
        nowPlaying = JamTrack.fromJson(m['now']);
        upNext = [for (final x in (m['up'] is List ? m['up'] as List : const [])) ?JamTrack.fromJson(x)];
        moreCount = m['more'] is int ? m['more'] as int : 0;
        others = [for (final x in (m['guests'] is List ? m['guests'] as List : const [])) '$x'];
        hostAllowsSkip = m['skip'] != false;
        mine = {for (final x in (m['mine'] is List ? m['mine'] as List : const [])) '$x'};
        if (role == JamRole.guest) notifyListeners();
        return true;
      case 'results':
        final c = _pending.remove(m['id']);
        c?.complete([for (final x in (m['items'] is List ? m['items'] as List : const [])) ?JamTrack.fromJson(x)]);
      case 'kicked':
        _guestEnded(tr('The host removed you from the Jam.'));
      case 'closed':
        _guestEnded(tr('The Jam has ended.'));
    }
    return false;
  }

  Future<List<JamTrack>> searchSongs(String q) {
    final ws = _ws;
    if (ws == null) return Future.value(const []);
    final id = ++_req;
    final c = Completer<List<JamTrack>>();
    _pending[id] = c;
    ws.add(jsonEncode({'t': 'search', 'id': id, 'q': q}));
    return c.future.timeout(const Duration(seconds: 25), onTimeout: () {
      _pending.remove(id);
      return const [];
    });
  }

  void addSong(JamTrack t) => _ws?.add(jsonEncode({'t': 'add', 'id': t.id}));
  void skip() => _ws?.add(jsonEncode({'t': 'skip'}));
  void removeSong(JamTrack t) => _ws?.add(jsonEncode({'t': 'remove', 'id': t.id}));

  void _closeGuest() {
    final ws = _ws;
    _ws = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete(const []);
    }
    _pending.clear();
    try {
      ws?.close();
    } catch (_) {
      // Already closed.
    }
  }

  void _guestEnded(String why) {
    if (_ws == null && role != JamRole.guest) return;
    _closeGuest();
    if (role == JamRole.guest) {
      role = JamRole.off;
      notice = why;
      notifyListeners();
    }
  }

  // ======================= both =======================

  /// Ends the Jam (host) or leaves it (guest).
  Future<void> stop() async {
    if (role == JamRole.host) {
      player.removeListener(_onPlayer);
      _push?.cancel();
      for (final p in _peers.values.toList()) {
        _send(p, {'t': 'closed'});
        try {
          await p.socket.close();
        } catch (_) {
          // Already closed.
        }
      }
      _peers.clear();
      _found.clear();
      _addedBy.clear();
      final s = _server;
      _server = null;
      await s?.close(force: true);
    } else if (role == JamRole.guest) {
      _closeGuest();
    }
    role = JamRole.off;
    // stop() finishes after dispose() when the app is closing.
    if (!_disposed) notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
