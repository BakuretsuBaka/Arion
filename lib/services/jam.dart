import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/featured.dart';
import '../core/remix.dart';
import '../core/external_track.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../sources/direct_link.dart';
import '../sources/khinsider.dart';
import '../sources/musify.dart';
import '../sources/resolver.dart';
import '../sources/saavn.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'jam_files.dart';
import 'jam_follower.dart';
import 'archive_upload.dart';
import 'local_upload.dart';
import 'podcast_share.dart';
import 'profile_picture.dart';
import 'song_match.dart' show bestMatch, matchScore;
import 'wrong_code_guard.dart';
import '../core/errors.dart';

/// A Jam like Spotify's: one device plays, everyone nearby (same Wi-Fi or the
/// host's hotspot) joins it with a code, searches and adds songs to the shared
/// queue. No server is involved: the host runs a tiny WebSocket server and the
/// guests talk to it directly. A song another device sends goes through the same
/// checks as one in a shared playlist, and its address must be on the internet:
/// never a file, nor anything on the host's own network. Links to uploaded
/// files are only taken when that is turned on.

enum JamRole { off, host, guest }

/// What a Jam needs from the player (the real one is [PlayerService]).
abstract interface class JamPlayer implements Listenable {
  Track? get current;

  /// The song a radio station says is on.
  String? get liveTitle;
  bool get playing;
  int get index;
  int get queueLength;
  List<Track> get queue;
  List<Track> get upNext;
  /// [alone]: nothing queued earlier plays after it.
  Future<void> playQueue(List<Track> tracks, {bool alone = false});
  void addToQueue(Track t, {bool next = false});
  void removeAt(int i);
  void move(int from, int to);
  /// [picked]: false when a guest asked, not you.
  Future<void> next({bool picked});
  Future<void> previous();
  Duration get position;
  /// How fast [position] moves.
  double get clockRate;

  /// The speed of the host this device plays in step with; null when it no
  /// longer follows one.
  Future<void> followJam(double? rate);

  /// Whether the sleep timer was to stop after the song; it is used up.
  bool takeSleep();
  Future<void> seek(Duration to);
  Future<void> pause();
  Future<void> play();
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

/// The Jam code in a message, such as a shared invite. Null when it has none.
String? jamCodeIn(String text) {
  for (final m in RegExp(r'(?<![\w-])\w{4}-\w{4}-\w{4}-\w(?![\w-])').allMatches(text)) {
    if (_address(m[0]!) != null) return m[0]!.toUpperCase();
  }
  return null;
}

/// Reads a code typed by a guest (case, spaces, dashes and look-alike letters
/// are forgiven), or the message it came in. Null when there is no valid one.
JamAddress? decodeJamCode(String text) => _address(text) ?? switch (jamCodeIn(text)) { null => null, final code => _address(code) };

JamAddress? _address(String text) {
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

/// Someone in the Jam. [named] is false for one who gave no name, though they
/// may be called "Guest 2"; [picture] is a small JPEG they picked.
typedef JamPerson = ({String name, bool named, Uint8List? picture});

/// What a guest sees of a song.
class JamTrack {
  const JamTrack({required this.id, required this.title, required this.artist, this.artUrl, this.durationMs, this.file = false, this.page, this.original, this.fx, this.track, this.addedBy, this.addedById, this.entry, this.yours, this.kind});

  /// The song itself, with where it plays from, for the one that is on: a
  /// device that listens too then plays exactly this one, and it can be liked.
  final Track? track;

  /// The guest who put it into the queue.
  final String? addedBy;
  final int? addedById;

  /// Which time of the song in the queue this is, as the host numbers them,
  /// and whether this guest added that one.
  final int? entry;
  final bool? yours;

  /// 'radio' or 'podcast': never looked for as a song.
  final String? kind;

  /// For an Audio Lab remix: the song it is made from and the effects, so a
  /// guest's device can do the same to its own copy.
  final JamTrack? original;
  final Map<String, dynamic>? fx;

  /// Where the song's page is, which lets a guest's device find the same one.
  final String? page;

  /// A file on the host's device, which a guest can keep a copy of.
  final bool file;

  final String id;
  final String title;
  final String artist;
  final String? artUrl;
  final int? durationMs;

  factory JamTrack.of(Track t) => JamTrack(
        id: t.id,
        title: t.rawTitle,
        artist: t.rawArtist,
        artUrl: t.artUrl != null && t.artUrl!.startsWith('http') ? t.artUrl : null,
        durationMs: t.duration?.inMilliseconds,
        page: !t.isLocal && t.pageUrl != null && t.pageUrl!.length <= 300 ? t.pageUrl : null,
        kind: _kindOf(t),
      );

  static String? _kindOf(Track t) => t.isRadio ? 'radio' : (t.isPodcast ? 'podcast' : null);

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        if (artUrl != null) 'art': artUrl,
        if (durationMs != null) 'ms': durationMs,
        if (file) 'file': true,
        if (page != null) 'page': page,
        if (original != null) 'original': original!.toJson(),
        if (fx != null) 'fx': fx,
        if (addedBy != null) 'by': addedBy,
        if (addedById != null) 'byId': addedById,
        if (entry != null) 'n': entry,
        if (yours != null) 'yours': yours,
        if (kind != null) 'kind': kind,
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
      file: j['file'] == true,
      page: j['page'] is String && (j['page'] as String).length <= 300 ? j['page'] as String : null,
      // One level only: an original is never a remix.
      original: j['original'] is Map && (j['original'] as Map)['original'] == null ? fromJson(j['original']) : null,
      fx: j['fx'] is Map ? RemixFx.fromJson(j['fx']).toJson() : null,
      track: switch (trackFromExternalJson(j['track'])) {
        final t? when t.id == id => t,
        _ => null,
      },
      addedBy: j['by'] is String ? j['by'] as String : null,
      addedById: j['byId'] is int ? j['byId'] as int : null,
      entry: j['n'] is int ? j['n'] as int : null,
      yours: j['yours'] is bool ? j['yours'] as bool : null,
      kind: const ['radio', 'podcast'].contains(j['kind']) ? j['kind'] as String : null,
    );
  }
}

/// One song in the host's queue: the same song there twice is two of these.
class _Entry {
  _Entry(this.track, this.number);
  Track track;
  final int number;

  /// The guest who added it.
  int? owner;
}

class _Peer {
  _Peer(this.id, this.socket);

  /// Lets this guest send and fetch song files. One who comes back after
  /// losing the connection keeps theirs.
  String key = [for (var i = 0; i < 16; i++) Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  int sent = 0;

  /// When each of their latest lookups was asked for.
  final finds = <DateTime>[];

  /// Their requests that have put a song into the queue.
  final added = <String>{};
  final int id;
  final WebSocket socket;
  String name = '';
  bool named = false;
  bool joined = false;

  /// Their picture as it was sent, and how often they changed it.
  String? picture;
  int pictures = 0;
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
  JamService(this.player, this.sources, {this.files, Future<List<LocalAddress>> Function()? findAddresses})
      : _findAddresses = findAddresses ?? localAddresses;

  final Future<List<LocalAddress>> Function() _findAddresses;

  final JamPlayer player;

  /// The song a remix is made from, as this device has it now.
  Track Function(Track remix)? sourceOf;
  final List<OnlineSource> sources;
  bool Function(String id) sourceOn = (_) => true;

  // Preserve the usual fast-source priority and include the remaining
  // enabled sources. Never open an arbitrary URL supplied by a guest.
  List<OnlineSource> get _enabledSources => [
    for (final id in const ['youtube', 'saavn', 'musify'])
      ...sources.where((s) => s.id == id && sourceOn(s.id)),
    ...sources.where((s) => !const ['youtube', 'saavn', 'musify'].contains(s.id) && sourceOn(s.id)),
  ];

  /// Songs that are files; null when this device has none to offer or take.
  final JamFiles? files;

  /// A guest's way to the host's files.
  JamAddress? _hostAddress;
  String? _fileKey;
  String? _resumeKey;

  /// Songs being sent or saved.
  final working = <String>{};
  final _copiedIds = <String>{};
  bool _isSavedId(String id) {
    final copy = files?.user.hostCopy('${Track.jamHostPrefix}$id');
    return copy != null && files!.user.isLiked(copy);
  }
  bool isSaved(JamTrack t) => _isSavedId(t.id);
  Set<String> get saved => {for (final id in _copiedIds) if (_isSavedId(id)) id};

  /// Most songs one guest may send in a Jam.
  static const maxSent = 100;

  /// Most songs one guest may ask the host to look up within [findsWithin].
  static const maxFinds = 200;
  static const findsWithin = Duration(minutes: 10);

  /// Looks a name up, so that one pointing into your network isn't fetched.
  @visibleForTesting
  Future<List<InternetAddress>> Function(String host) lookUp = InternetAddress.lookup;

  /// Whether one of [t]'s addresses is a public name for a private place.
  Future<bool> _leadsHome(Track t) async {
    final song = t.remix?.source ?? t;
    for (final each in [?song.uri, ...song.alternateUris, ?t.artUrl]) {
      final uri = Uri.tryParse(each.replaceFirst(StreamResolver.ytdlpScheme, ''));
      if (uri == null || !const ['http', 'https'].contains(uri.scheme)) continue;
      // A number was already judged for what it is.
      if (InternetAddress.tryParse(uri.host) != null) continue;
      try {
        if ((await lookUp(uri.host).timeout(const Duration(seconds: 3))).any(_isHome)) return true;
      } catch (_) {
        // Unknown names play nowhere.
      }
    }
    return false;
  }

  static bool _isHome(InternetAddress address) {
    if (address.isLoopback || address.isLinkLocal) return true;
    var raw = address.rawAddress;
    if (raw.length == 16) {
      // Unique local, or an IPv4 address written as IPv6.
      if (raw[0] & 0xfe == 0xfc) return true;
      if (raw.take(10).any((b) => b != 0) || raw[10] != 0xff || raw[11] != 0xff) return raw.every((b) => b == 0);
      raw = raw.sublist(12);
    }
    final a = raw[0], b = raw[1];
    return a == 0 || a == 10 || a == 127 || a == 169 && b == 254 || a == 172 && b >= 16 && b < 32 || a == 192 && b == 168 || a == 100 && b >= 64 && b < 128;
  }

  /// Called with something to tell the user outside the Jam page.
  void Function(String message)? onNotice;

  /// The online song a file of yours is, when Arion has met it.
  Track? Function(Track file)? onlineCopy;

  /// The link of an upload you made of a file, while it works.
  String? Function(Track file)? uploadLink;

  Track _uploaded(String link, String title, String artist, Duration? length) => Track(
        id: 'link:$link',
        title: title,
        artist: artist.isEmpty ? 'Unknown artist' : artist,
        duration: length,
        origin: TrackOrigin.link,
        uri: link,
        pageUrl: link,
      );

  /// A file's path stays private: guests know it by a made-up name.
  final _publicIds = <String, String>{};
  final _public = <String, Track>{};

  String _publicId(Track t) {
    if (!t.isLocal) return t.id;
    return _publicIds.putIfAbsent(t.id, () {
      final id = 'file:${Random.secure().nextInt(1 << 32).toRadixString(16)}${_publicIds.length}';
      _public[id] = t;
      return id;
    });
  }

  JamTrack _shown(Track t) {
    if (t.remix case final remix?) {
      return JamTrack(
        id: _publicId(t),
        title: t.rawTitle,
        artist: t.rawArtist,
        artUrl: t.artUrl != null && t.artUrl!.startsWith('http') ? t.artUrl : null,
        durationMs: t.duration?.inMilliseconds,
        original: _shown(sourceOf?.call(t) ?? remix.source),
        fx: remix.fx.toJson(),
      );
    }
    var shown = JamTrack.of(t);
    // A paid feed's cover and page addresses can hold the key too.
    if (_privateEpisode(t)) shown = JamTrack(id: shown.id, title: shown.title, artist: shown.artist, durationMs: shown.durationMs, kind: shown.kind);
    if (!t.isLocal) return shown;
    _public[_publicId(t)] = t;
    return JamTrack(id: _publicId(t), title: shown.title, artist: shown.artist, durationMs: shown.durationMs, file: true);
  }

  JamRole role = JamRole.off;

  /// What this device's user calls themselves, for the guests to see.
  String Function() myName = () => '';

  /// This device's user's picture as text (see [makeProfilePicture]); empty
  /// for none.
  String Function() myPicture = () => '';

  /// Everyone's picture by their number in the Jam; the host is 0. Kept as
  /// read, so that it isn't decoded again for every redraw.
  final Map<int, Uint8List> _pictures = {};

  /// The most pictures kept: those of guests who left go first.
  static const _mostPictures = 40;

  /// How often one guest may change their picture.
  static const _mostChanges = 20;

  void _setPicture(int id, Uint8List? picture) {
    _pictures.remove(id);
    if (picture == null) return;
    _pictures[id] = picture;
    while (_pictures.length > _mostPictures) {
      _pictures.remove(_pictures.keys.firstWhere((id) => id != 0));
    }
  }

  /// Guests who gave no name, for a guest.
  final Set<int> _nameless = {};

  JamPerson _guest(_Peer p) => (name: p.name, named: p.named, picture: _pictures[p.id]);

  /// Tells the others of a new name (a host's) or picture.
  void introduce() {
    if (role == JamRole.host) {
      _showMyPicture();
      _sendAll();
      notifyListeners();
    } else if (role == JamRole.guest) {
      _sendMyPicture();
    }
  }

  void _showMyPicture() {
    _setPicture(0, readProfilePicture(myPicture()));
    _sendPicture(0, myPicture());
  }

  void _sendMyPicture() => _ws?.add(jsonEncode({'t': 'picture', 'jpg': myPicture()}));

  /// Gives every guest the picture of [id]; empty when they have none (now).
  void _sendPicture(int id, String picture) {
    for (final p in _peers.values.where((p) => p.joined)) {
      _send(p, {'t': 'picture', 'id': id, 'jpg': picture});
    }
  }

  static String _shortName(String name) => String.fromCharCodes(name.trim().runes.take(24));

  /// What a host says it can do beyond the first version: songs of every
  /// source sent as they are, and guests pausing, seeking and going back.
  static const _version = 2;

  /// Sources a Jam reaches through [sources]; the other kinds of song (links,
  /// websites, podcasts, radio) are played from their own address.
  static const _elsewhere = {TrackOrigin.link, TrackOrigin.site, TrackOrigin.podcast, TrackOrigin.radio};

  /// An address on the internet, not on someone's own network: a guest must
  /// not have the host's device knock at the doors of its home.
  static bool _outside(String uri) {
    final host = Uri.tryParse(uri.replaceFirst(StreamResolver.ytdlpScheme, ''))?.host.toLowerCase() ?? '';
    if (host.contains(':') || DirectLink.ownNetwork.hasMatch(host)) return false;
    // A number in another spelling (0x7f.1) is a name to no one.
    final last = host.split('.').where((part) => part.isNotEmpty).lastOrNull ?? '';
    return !RegExp(r'^(\d|0x)').hasMatch(last) || InternetAddress.tryParse(host)?.address == host;
  }

  /// Whether [t], as another device describes it, can be played here as it is:
  /// from a source that is on, at an address of the kind that source has. No
  /// web address into someone's own network, whatever source it claims.
  bool _playsHere(Track t) {
    final song = t.remix?.source ?? t;
    final uri = song.uri;
    if (uri == null || song.isLocal || song.fromJamHost) return false;
    final elsewhere = _elsewhere.contains(song.origin);
    for (final each in [uri, ...song.alternateUris]) {
      final address = each.replaceFirst(StreamResolver.ytdlpScheme, '');
      final web = const ['http', 'https'].contains(Uri.tryParse(address)?.scheme);
      // A source's own kind of address ("musify:12") is checked when read.
      if (web ? !_outside(address) : elsewhere) return false;
    }
    return elsewhere ? sourceOn(song.origin.name) : _enabledSources.any((s) => s.id == song.origin.name);
  }

  /// A paid feed's episodes are as private as the feed.
  static bool _privateEpisode(Track t) =>
      t.origin == TrackOrigin.podcast && (PodcastShare.isPrivate(t.uri ?? '') || PodcastShare.isPrivate(t.albumId ?? ''));

  /// [t] as another device can play it; null for a file, and for a podcast
  /// whose address may hold the listener's own key.
  static Map<String, dynamic>? _asSent(Track t) {
    final song = t.remix?.source ?? t;
    if (song.isLocal || song.fromJamHost || _privateEpisode(song)) return null;
    final sent = t.toPortableJson();
    // As it will be read: one that wouldn't be accepted isn't worth sending.
    if (trackFromExternalJson(sent) == null) return null;
    // Its page or cover may carry the listener's own key.
    if (song.origin == TrackOrigin.podcast) {
      sent.removeWhere((key, value) => const ['pageUrl', 'artUrl'].contains(key) && PodcastShare.isPrivate('$value'));
    }
    return jsonEncode(sent).length > 5000 ? null : sent;
  }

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

  /// Guests whose connection broke, by their key, in case they come back.
  final Map<String, _Peer> _away = {};
  final Map<String, Track> _found = {};
  /// The queue as guests know it, one for each song in it, in its order.
  List<_Entry> _entries = [];
  int _nextEntry = 1;

  /// Brings [_entries] up to the player's queue: each keeps its number and
  /// owner wherever it has moved to.
  void _follow() {
    final queue = player.queue;
    final left = Map<Track, List<_Entry>>.identity();
    for (final e in _entries) {
      (left[e.track] ??= []).add(e);
    }
    final found = [for (final t in queue) left[t]?.isNotEmpty ?? false ? left[t]!.removeAt(0) : null];
    // A song swapped for an edited or downloaded copy keeps its place.
    _Entry swapped(int i, Track t) {
      if (queue.length == _entries.length) {
        final e = _entries[i];
        if ((left[e.track]?.contains(e) ?? false) && _publicId(e.track) == _publicId(t)) return e..track = t;
      }
      return _Entry(t, _nextEntry++);
    }

    _entries = [for (final (i, t) in queue.indexed) found[i] ?? swapped(i, t)];
  }

  List<_Entry> get _upcoming => player.index < 0 ? const [] : _entries.sublist(min(player.index + 1, _entries.length));

  /// The upcoming song a guest means: by its number, else (a guest of an
  /// earlier version) the last of that song, their own copy first.
  _Entry? _meant(_Peer p, Map<String, dynamic> m) {
    _follow();
    final id = m['id'];
    if (id is! String) return null;
    if (m['n'] case final int n) return _upcoming.where((e) => e.number == n).firstOrNull;
    final same = _upcoming.where((e) => _publicId(e.track) == id);
    return same.where((e) => e.owner == p.id).lastOrNull ?? same.lastOrNull;
  }
  String _lastKey = '';
  Timer? _push;

  /// Guests may change what's playing: skip, play a song now, reorder and
  /// remove upcoming songs (host's setting). Adding songs is always allowed.
  bool allowControl = true;

  String? get code => role == JamRole.host && address != null ? encodeJamCode(address!.ip, _port, _token) : null;

  /// The code to bring someone else in with, which a guest has too.
  String? get inviteCode {
    if (role != JamRole.guest) return code;
    final a = _hostAddress, ip = a?.host.split('.').map(int.tryParse).nonNulls.toList();
    return a == null || ip!.length != 4 ? null : encodeJamCode(ip, a.port, a.token);
  }

  /// Everyone in the Jam, the host first; an empty name is one not known.
  List<JamPerson> get people {
    final host = role == JamRole.host ? _shortName(myName()) : hostName;
    return [
      (name: host, named: host.isNotEmpty, picture: _pictures[0]),
      if (role == JamRole.host)
        for (final p in _peers.values) if (p.joined) _guest(p),
      if (role != JamRole.host)
        for (final (i, name) in others.indexed) _person(i < _otherIds.length ? _otherIds[i] : null, name),
    ];
  }

  JamPerson _person(int? id, String name) => (name: name, named: !_nameless.contains(id), picture: _pictures[id]);

  /// Who added [t], for a guest; null for the host's own.
  JamPerson? adderOf(JamTrack t) => t.addedBy == null ? null : _person(t.addedById, t.addedBy!);

  /// Who added each of [up], the songs coming up: null for the host's own.
  List<JamPerson?> addersOf(List<Track> up) {
    _follow();
    final guests = {for (final p in [..._away.values, ..._peers.values]) p.id: _guest(p)};
    final entries = _upcoming;
    return [for (var i = 0; i < up.length; i++) i < entries.length ? guests[entries[i].owner] : null];
  }
  List<String> get guestNames => [for (final p in _peers.values) if (p.joined) p.name];
  List<(int, JamPerson)> get guests => [for (final p in _peers.values) if (p.joined) (p.id, _guest(p))];

  // ---- guest ----
  WebSocket? _ws;
  int _req = 0;
  final Map<int, Completer<List<JamTrack>>> _pending = {};
  final Map<int, Completer<bool?>> _finding = {};
  JamTrack? nowPlaying;
  bool playing = false;
  List<JamTrack> upNext = const [];
  int moreCount = 0;
  List<String> others = const [];
  List<int> _otherIds = const [];
  bool hostAllowsControl = true;

  /// What the host calls themselves; empty when they gave no name.
  String hostName = '';
  int _hostVersion = 1;

  /// Whether this guest can pause, seek and go back, not only skip.
  bool get canControl => role == JamRole.guest && hostAllowsControl && _hostVersion >= 2;

  /// Whether the host takes songs of any source, podcasts and radio included.
  bool get takesAll => _hostVersion >= 2;

  /// How fast the host's song runs; an older Arion doesn't say.
  double _hostRate = 1;
  static double _rateIn(Map m) => switch (m['rate']) {
        final num r when r >= .25 && r <= 4 => r.toDouble(),
        _ => 1,
      };

  /// Where the host is in the song by now.
  Duration get position {
    final ms = _hostMs, at = _hostAt;
    if (ms == null || at == null) return Duration.zero;
    final now = ms + (playing && !_reconnecting ? (DateTime.now().difference(at).inMilliseconds * _hostRate).round() : 0);
    final length = nowPlaying?.durationMs;
    return Duration(milliseconds: length == null || length <= 0 ? now : min(now, length));
  }
  Set<String> mine = {};

  /// For a guest: the song the host's radio station says is on.
  String? onAir;

  /// Whether this device plays the Jam's music itself, in step with the host.
  bool get listenHere => _follower?.active ?? false;
  JamFollower? _follower;

  /// Set while this device is playing the Jam's song itself, so that its own
  /// player's "play" isn't taken for a guest adding a song.
  bool get rendering => _follower?.busy ?? false;

  /// A song of the Jam this device can't play (shown on the Jam page).
  JamTrack? cantPlay;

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
    _pictures.clear();
    _showMyPicture();
    _server!.listen(_onRequest, onError: (_) {});
    player.addListener(_onPlayer);
    // Guests listening on their own devices keep their place against this.
    _tick = Timer.periodic(const Duration(seconds: 3), (_) => _sendPosition());
    notifyListeners();
    return null;
  }

  Timer? _tick;

  /// Listens anew at the same place, for a system that closed the socket
  /// while the app slept. Guests who are still connected stay so.
  Future<void> reopen() async {
    final old = _server;
    if (role != JamRole.host || old == null) return;
    try {
      // Not waiting for a file a sleeping connection was being sent.
      await old.close(force: true);
    } catch (_) {
      // The system had closed it.
    }
    for (var i = 0; i < 5; i++) {
      if (role != JamRole.host || !identical(_server, old)) return;
      try {
        final server = await HttpServer.bind(InternetAddress.anyIPv4, _port);
        if (role != JamRole.host || !identical(_server, old)) return await server.close(force: true);
        _server = server..listen(_onRequest, onError: (_) {});
        return;
      } on SocketException catch (e) {
        debugPrint('The Jam can’t listen again yet: ${e.osError?.errorCode}');
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  void _sendPosition() {
    final now = player.current;
    if (role != JamRole.host || now == null) return;
    final m = {'t': 'pos', 'id': _publicId(now), 'ms': player.position.inMilliseconds, 'playing': player.playing, 'rate': player.clockRate};
    for (final p in _peers.values.where((p) => p.joined)) {
      _send(p, m);
    }
  }

  void selectAddress(LocalAddress a) {
    address = a;
    notifyListeners();
  }

  Future<void> _onRequest(HttpRequest req) async {
    try {
      if (req.uri.path == '/jam/song') {
        await _onSong(req);
        return;
      }
      final joined = _peers.values.where((p) => p.joined).length;
      // A guest coming back takes their own place, though the old connection
      // hasn't been noticed to be dead yet.
      final back = req.uri.queryParameters['r'];
      final returning = back != null && _peers.values.any((p) => p.joined && p.key == back);
      final full = joined >= maxGuests && !returning || _peers.length - joined >= maxWaiting;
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

  /// A guest sends one of their songs, or takes one that is queued.
  Future<void> _onSong(HttpRequest req) async {
    final res = req.response;
    try {
      // A player that streams a song can't send headers of its own, so the
      // key may also come in the address.
      final key = req.headers.value('x-jam-key') ?? req.uri.queryParameters['key'];
      final peer = _peers.values.where((p) => p.joined && p.key == key).firstOrNull;
      final files = this.files;
      if (peer == null || files == null) {
        res.statusCode = HttpStatus.forbidden;
      } else if (req.method == 'POST') {
        final name = JamFiles.safeName(req.uri.queryParameters['name'] ?? '');
        if (name == null || peer.sent >= maxSent || req.contentLength > JamFiles.maxBytes) {
          res.statusCode = HttpStatus.badRequest;
          return;
        }
        peer.sent++;
        final track = await files.receive(req, name);
        if (track == null) {
          res.statusCode = HttpStatus.unsupportedMediaType;
          return;
        }
        if (!await _queue(peer, track, next: req.uri.queryParameters['next'] == '1', now: req.uri.queryParameters['now'] == '1', op: req.uri.queryParameters['op'])) {
          res.statusCode = HttpStatus.unprocessableEntity;
        }
      } else {
        // Only what is playing or coming up can be taken.
        final track = _public[req.uri.queryParameters['id']];
        final wanted = track != null &&
            [player.current, ...player.upNext].any((t) => t?.id == track.id);
        final file = wanted ? File(track.path ?? '') : null;
        if (file == null || !file.existsSync()) {
          res.statusCode = HttpStatus.notFound;
          return;
        }
        res.headers.set('x-jam-name', Uri.encodeComponent(file.uri.pathSegments.last));
        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        final size = file.lengthSync();
        // Players that stream a song ask for parts of it to seek.
        final range = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '');
        var from = 0, to = size - 1;
        if (range != null) {
          final a = int.tryParse(range.group(1)!), b = int.tryParse(range.group(2)!);
          if (a == null && b != null) {
            from = (size - b).clamp(0, size);
          } else if (a != null) {
            from = a;
            if (b != null) to = b < to ? b : to;
          }
          if (from > to || (a == null && b == null)) {
            res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
            return;
          }
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$size');
        }
        res.contentLength = size == 0 ? 0 : to - from + 1;
        if (size > 0) await res.addStream(file.openRead(from, to + 1));
      }
    } catch (e) {
      debugPrint('A song did not get through: ${e.runtimeType}');
      try {
        res.statusCode = HttpStatus.internalServerError;
      } catch (_) {
        // The answer has already started.
      }
    } finally {
      try {
        await res.close();
      } catch (_) {
        // The guest hung up.
      }
    }
  }

  /// [now] plays it right away (only if guests may change what's playing),
  /// leaving the rest of the queue after it.
  /// Whether [p] is still a guest of this Jam: a lookup or an upload can
  /// finish after they were removed, or after the Jam ended.
  bool _stillHere(_Peer p) => role == JamRole.host && identical(_peers[p.id], p);

  /// False when the player didn't take it: a blocked artist, a song that
  /// can't be played, or one you don't have while offline.
  Future<bool> _queue(_Peer p, Track t, {bool next = false, bool now = false, String? op}) async {
    if (!_stillHere(p)) return false;
    // One request puts one song in, however many ways it arrived.
    if (op != null && !p.added.add(op)) return true;
    final before = Set<Track>.identity()..addAll(player.queue);
    // A copy of its own, so that this time of it is told from any other.
    final copy = t.copyWith();
    final idle = player.current == null;
    if (idle) {
      await player.playQueue([copy]);
    } else {
      player.addToQueue(copy, next: next || now && allowControl);
    }
    final added = player.queue.where((q) => q.id == t.id && !before.contains(q)).firstOrNull;
    if (added == null) {
      p.added.remove(op);
      return false;
    }
    _follow();
    _entries.where((e) => identical(e.track, added)).firstOrNull?.owner = p.id;
    if (!idle && now && allowControl) await player.next(picked: false);
    _lastKey = '';
    _onPlayer();
    return true;
  }

  void _drop(_Peer p) {
    if (_peers.remove(p.id) != null) {
      try {
        p.socket.close();
      } catch (_) {
        // Already closed.
      }
      if (role == JamRole.host) {
        if (p.joined) {
          _away[p.key] = p;
          while (_away.length > maxGuests) {
            _away.remove(_away.keys.first);
          }
        }
        _lastKey = '';
        notifyListeners();
        _sendAll();
      }
    }
  }

  /// [p] is the guest who had [key]: their songs stay theirs, and a
  /// connection of theirs that hasn't been noticed to be dead goes.
  void _welcomeBack(_Peer p, String key) {
    final live = _peers.values.where((q) => q.joined && q.key == key).firstOrNull;
    final old = live ?? _away[key];
    if (old == null) return;
    _away.remove(key);
    if (live != null) {
      _peers.remove(live.id);
      live.socket.close().ignore();
    }
    p
      ..key = key
      ..picture = old.picture
      ..pictures = old.pictures
      ..sent = old.sent;
    _setPicture(p.id, _pictures[old.id]);
    _pictures.remove(old.id);
    p.finds.addAll(old.finds);
    p.added.addAll(old.added);
    for (final e in _entries) {
      if (e.owner == old.id) e.owner = p.id;
    }
  }

  void kick(int id) {
    final p = _peers[id];
    if (p == null) return;
    _send(p, {'t': 'kicked'});
    _drop(p);
    _away.remove(p.key);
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
    final shown = up.take(40).toList(), by = addersOf(shown), entries = _upcoming;
    final now = player.current;
    return {
      't': 'state',
      'v': _version,
      'host': _shortName(myName()),
      'you': p.id,
      // To be known again after a broken connection, and to fetch files with.
      'resume': p.key,
      if (files != null) 'key': p.key,
      'playing': player.playing,
      'pos': player.position.inMilliseconds,
      'rate': player.clockRate,
      if (now != null) 'now': {..._shown(now).toJson(), 'track': ?_asSent(now)},
      'onAir': ?_onAirHere,
      'up': [
        for (final (i, t) in shown.indexed)
          {..._shown(t).toJson(), 'by': ?by[i]?.name, if (by[i] != null) 'byId': entries[i].owner, if (i < entries.length) 'n': entries[i].number, if (i < entries.length) 'yours': entries[i].owner == p.id},
      ],
      'more': max(0, up.length - 40),
      'guests': [for (final q in _peers.values) if (q.joined) q.name],
      'ids': [for (final q in _peers.values) if (q.joined) q.id],
      'nameless': [for (final q in [..._away.values, ..._peers.values]) if (!q.named) q.id],
      'control': allowControl,
      // What guests of an earlier version read.
      'skip': allowControl,
      'mine': [for (final e in entries) if (e.owner == p.id) _publicId(e.track)],
    };
  }

  String? get _onAirHere => player.current?.isRadio ?? false ? player.liveTitle : null;

  void _sendAll() {
    for (final p in _peers.values.where((p) => p.joined)) {
      _send(p, _state(p));
    }
  }

  void _onPlayer() {
    if (role != JamRole.host || _peers.isEmpty && _away.isEmpty) return;
    // At once, so that no change of the queue is missed.
    _follow();
    if (_peers.isEmpty) return;
    // The order of what is coming up counts too: moving a song changes
    // nothing else.
    final key = '${player.current?.id}|$_onAirHere|${player.playing}|${player.clockRate}|${player.index}|${player.queueLength}|${Object.hashAll(_upcoming.map((e) => e.number))}|${Object.hashAll(player.upNext.map((t) => t.id))}';
    if (key == _lastKey) return;
    _lastKey = key;
    _push?.cancel();
    _push = Timer(const Duration(milliseconds: 200), _sendAll);
  }

  void setAllowControl(bool v) {
    allowControl = v;
    notifyListeners();
    _sendAll();
  }

  Future<void> _onGuestMessage(_Peer p, dynamic data) async {
    if (data is! String || data.length > profilePictureLength + 100) return;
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
        p.named = name.isNotEmpty;
        p.name = name.isEmpty ? tr('Guest {0}', ['${p.id}']) : name;
        final was = m['was'];
        final returning = was is String && (_away.containsKey(was) || _peers.values.any((q) => q.joined && q.key == was));
        // Several can have been let in while there was room for one.
        if (!returning && _peers.values.where((q) => q.joined).length >= maxGuests) return _drop(p);
        if (was is String) _welcomeBack(p, was);
        p.joined = true;
        notifyListeners();
        _lastKey = '';
        _sendAll();
        // The pictures there are; theirs comes in a message of its own.
        _send(p, {'t': 'picture', 'id': 0, 'jpg': myPicture()});
        for (final q in [..._away.values, ..._peers.values]) {
          if (q.picture case final jpg? when q != p) _send(p, {'t': 'picture', 'id': q.id, 'jpg': jpg});
        }
        // One who came back has a new number.
        if (p.picture case final jpg?) _sendPicture(p.id, jpg);
      case 'picture':
        final jpg = m['jpg'] is String ? m['jpg'] as String : '';
        if (!p.joined || jpg == (p.picture ?? '') || p.pictures >= _mostChanges) return;
        final read = readProfilePicture(jpg);
        if (read == null && jpg.isNotEmpty) return;
        p.pictures++;
        p.picture = read == null ? null : jpg;
        _setPicture(p.id, read);
        _sendPicture(p.id, jpg);
        notifyListeners();
      case 'search':
        if (!p.joined) return;
        final id = m['id'];
        final q = (m['q'] is String ? m['q'] as String : '').trim();
        if (id is! int || q.isEmpty || q.length > 120) return;
        final found = await _search(q);
        _send(p, {'t': 'results', 'id': id, 'items': [for (final t in found) _shown(t).toJson()]});
      case 'add':
        if (!p.joined) return;
        // A search result: online, or one of the host's files.
        final t = _found[m['id']] ?? _public[m['id']];
        if (t == null) return;
        await _queue(p, t);
      case 'find':
        // A song from anywhere in the guest's app: the very one where it
        // passes the checks of a shared playlist's songs, else the host looks
        // it up in its own sources.
        if (!p.joined) return;
        final id = m['id'];
        if (id is! int) return;
        final title = m['title'], artist = m['artist'];
        final op = switch (m['op']) { final String op when op.length <= 40 => op, _ => null };
        // Already in the queue, by the other way of sending it.
        if (op != null && p.added.contains(op)) return _send(p, {'t': 'found', 'id': id, 'ok': true});
        final asked = DateTime.now();
        p.finds.removeWhere((at) => asked.difference(at) > findsWithin);
        if (p.finds.length >= maxFinds || title is! String || artist is! String || title.trim().isEmpty || title.length > 200 || artist.length > 200) {
          // Said at once, not left waiting.
          return _send(p, {'t': 'found', 'id': id, 'ok': false});
        }
        p.finds.add(asked);
        final ms = m['ms'];
        Track? t;
        final link = m['link'];
        try {
          // Only an address of the upload sites.
          t = _exact(m['track']) ?? (link is String && (LocalUpload.isLink(link) || ArchiveUpload.isLink(link))
              ? _uploaded(link, title.trim(), artist.trim(), ms is int && ms > 0 ? Duration(milliseconds: ms) : null)
              : await _byId(m['tid'], m['page'], title.trim(), artist.trim(), ms));
          if (t != null && await _leadsHome(t)) t = null;
        } catch (_) {
          t = null;
        }
        // Nothing found by searching is that station or episode.
        final only = m['kind'] != null || m['track'] is Map && const ['radio', 'podcast'].contains((m['track'] as Map)['origin']);
        try {
          if (!only) t ??= await _matchOnline('${artist.trim()} - ${title.trim()}', m['tid'], ms is int && ms > 0 ? Duration(milliseconds: ms) : null);
        } catch (_) {
          t = null;
        }
        final here = _stillHere(p);
        final added = t != null && here && await _queue(p, t, next: m['next'] == true, now: m['now'] == true, op: op);
        if (_stillHere(p)) _send(p, {'t': 'found', 'id': id, 'ok': added});
      case 'skip':
        if (p.joined && allowControl) await player.next(picked: false);
      case 'previous':
        if (!p.joined || !allowControl) return;
        await player.previous();
        // Back at the start of the same song, nothing else says so.
        _sendPosition();
      case 'pause':
        if (p.joined && allowControl) await player.pause();
      case 'resume':
        if (p.joined && allowControl && player.current != null) await player.play();
      case 'seek':
        final to = m['ms'], now = player.current;
        // Meant for a song that has ended since, it would move the next one.
        if (!p.joined || !allowControl || to is! int || to < 0 || now == null || now.isRadio || m['id'] != _publicId(now)) return;
        await player.seek(Duration(milliseconds: to));
        _sendPosition();
      case 'remove':
        final e = p.joined ? _meant(p, m) : null;
        // Anyone may take back their own song; the rest only if allowed.
        if (e == null || e.owner != p.id && !allowControl) return;
        player.removeAt(_entries.indexOf(e));
      case 'play':
        // A song in the queue, now.
        final e = p.joined && allowControl ? _meant(p, m) : null;
        if (e == null) return;
        player.move(_entries.indexOf(e), player.index + 1);
        await player.next(picked: false);
      case 'move':
        final to = m['to'];
        final e = p.joined && allowControl && to is int ? _meant(p, m) : null;
        if (e == null || to is! int) return;
        final at = _entries.indexOf(e);
        final target = player.index + 1 + to.clamp(0, player.upNext.length - 1);
        if (target != at) player.move(at, target);
    }
  }

  /// The song another device sent as it is, when it can be played here.
  Track? _exact(Object? sent) {
    final t = trackFromExternalJson(_withoutHomeAddresses(sent));
    return t != null && _playsHere(t) ? t : null;
  }

  /// A song's covers and pages are fetched too: none from your own network.
  static Object? _withoutHomeAddresses(Object? value) => switch (value) {
    final Map map => <String, dynamic>{
      for (final e in map.entries)
        if (!(const ['artUrl', 'pageUrl', 'albumUrl'].contains(e.key) && e.value is String && (e.value as String).startsWith('http') && !_outside(e.value as String)))
          '${e.key}': _withoutHomeAddresses(e.value),
    },
    final List list => [for (final v in list) _withoutHomeAddresses(v)],
    _ => value,
  };

  static final _khinsiderPage = RegExp(r'^https://downloads\.khinsider\.com/game-soundtracks/album/[^/?#]+/[^/?#]+\.mp3$');

  /// The very song the guest means, when it comes from a source the host has
  /// and the guest sent its id: no search, so no other version. Only the
  /// source's own id format is accepted, so nothing else is ever opened.
  /// Null when it isn't one of those, or the host can't get it.
  Future<Track?> _byId(Object? tid, Object? page, String title, String artist, Object? ms) async {
    final length = ms is int && ms > 0 ? Duration(milliseconds: ms) : null;
    final who = artist.isEmpty ? 'Unknown artist' : artist;
    // Its search finds albums, not songs. The page alone names the song: the
    // id, which holds it too, is often too long for an earlier version to send.
    if (page is String && _khinsiderPage.hasMatch(page) && _enabledSources.any((s) => s.id == 'khinsider')) {
      return Track(
        id: '${KhinsiderSource.scheme}$page',
        title: title,
        artist: who,
        album: 'Unknown album',
        albumId: page.substring(0, page.lastIndexOf('/')),
        origin: TrackOrigin.khinsider,
        duration: length,
        uri: '${KhinsiderSource.scheme}$page',
        pageUrl: page,
        downloadExtension: 'mp3',
      );
    }
    if (tid is! String || tid.length > 100) return null;
    if (tid.startsWith('yt:') && _enabledSources.any((s) => s.id == 'youtube')) {
      final video = tid.substring(3);
      if (!RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(video)) return null;
      return YouTubeMusicSource.track(videoId: video, title: title, artist: artist, duration: length);
    }
    if (tid.startsWith(MusifySource.scheme) && _enabledSources.any((s) => s.id == 'musify')) {
      final song = tid.substring(MusifySource.scheme.length);
      if (!RegExp(r'^[0-9]{1,12}$').hasMatch(song)) return null;
      return Track(
        id: tid,
        title: title,
        artist: who,
        album: title,
        origin: TrackOrigin.musify,
        duration: length,
        uri: tid,
        pageUrl: '${MusifySource.base}/track/$song',
        downloadExtension: 'mp3',
      );
    }
    if (tid.startsWith('saavn:') && page is String && page.length <= 300) {
      final token = RegExp(r'^https://www\.jiosaavn\.com/song/[^/]+/([A-Za-z0-9_-]{1,60})$').firstMatch(page)?.group(1);
      if (token == null) return null;
      for (final s in _enabledSources.whereType<SaavnSource>()) {
        final t = await s.song(token, pageUrl: page).timeout(const Duration(seconds: 12));
        if (t != null && t.isPlayable) return t;
      }
    }
    return null;
  }

  /// Search enabled sources concurrently so even the last source gets a
  /// chance before the guest's request expires. Exact IDs win, followed by
  /// the first confident match in the usual source order.
  Future<Track?> _matchOnline(String query, Object? id, Duration? duration) async {
    final asked = bareTitle(query);
    final results = await Future.wait(_enabledSources.map((source) async {
      try {
        return [
          for (final r in await source.search(asked).timeout(const Duration(seconds: 12)))
            if (r.kind == ResultKind.track && r.track?.isPlayable == true) r.track!,
        ];
      } catch (_) {
        return <Track>[];
      }
    }));
    for (final tracks in results) {
      for (final track in tracks) {
        if (track.id == id) return track;
      }
    }
    for (final tracks in results) {
      final match = bestMatch(query, tracks, duration: duration);
      if (match != null && matchScore(query, match, duration: duration) >= .9) return match;
    }
    return bestMatch(query, [for (final tracks in results) ...tracks], duration: duration);
  }

  /// Songs for a guest's search: a few of the best from each of the main
  /// sources, mixed. Only these can be added, which is what keeps guests from
  /// making the host open anything else.
  Future<List<Track>> _search(String q) async {
    final chosen = _enabledSources;
    final lists = await Future.wait(chosen.map((s) async {
      try {
        final r = await s.search(q).timeout(const Duration(seconds: 12));
        return [for (final x in r) if (x.kind == ResultKind.track && x.track != null && x.track!.isPlayable) x.track!];
      } catch (_) {
        return <Track>[];
      }
    }));
    // The host's own files first.
    final own = files?.search(q, limit: 10) ?? const <Track>[];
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
    return [...own, ...out];
  }

  // ======================= guest =======================

  /// Joins a Jam. Returns an error message, or null when it worked.
  Future<String?> join(String codeText, String name, {bool listen = false}) async {
    if (active) return null;
    final a = decodeJamCode(codeText);
    if (a == null) return tr('That code doesn’t look right. It has 13 letters and digits.');
    WebSocket ws;
    try {
      ws = await WebSocket.connect(a.uri.toString()).timeout(const Duration(seconds: 6));
    } catch (_) {
      return tr('Couldn’t reach the host. Both devices need to be on the same Wi-Fi, or you on the host’s hotspot.');
    }
    _hostAddress = a;
    _guestName = name.trim();
    _fileKey = null;
    _resumeKey = null;
    working.clear();
    _copiedIds.clear();
    nowPlaying = null;
    onAir = null;
    playing = false;
    upNext = const [];
    moreCount = 0;
    others = const [];
    _otherIds = const [];
    _nameless.clear();
    _pictures.clear();
    hostName = '';
    _hostVersion = 1;
    _hostMs = null;
    _hostAt = null;
    mine = {};
    notice = null;
    final err = await _greet(ws);
    if (err != null) {
      identical(ws, _ws) ? _closeGuest() : unawaited(ws.close());
      return err;
    }
    role = JamRole.guest;
    cantPlay = null;
    if (listen) setListenHere(true);
    notifyListeners();
    if (ws.readyState != WebSocket.open) _lost(ws);
    return null;
  }

  String _guestName = '';

  /// When the host was last heard from.
  DateTime _heardAt = DateTime.now();

  /// Says hello on [ws] and waits for the host's first answer: null when it
  /// came, else what went wrong.
  Future<String?> _greet(WebSocket ws) async {
    ws.pingInterval = const Duration(seconds: 15);
    _ws = ws;
    final first = Completer<String?>();
    void over() => first.isCompleted ? _lost(ws) : first.complete(tr('The host closed the connection.'));
    ws.listen(
      (data) {
        if (!identical(ws, _ws)) return; // left, maybe in another Jam by now
        _heardAt = DateTime.now();
        if (_onHostMessage(data) && !first.isCompleted) first.complete(null);
      },
      onDone: over,
      onError: (_) => over(),
      cancelOnError: true,
    );
    // The key of an earlier connection to this Jam: the host then knows which
    // guest is back, and whose songs are theirs.
    ws.add(jsonEncode({'t': 'hello', 'name': _guestName, 'was': ?(_resumeKey ?? _fileKey)}));
    final err = await first.future.timeout(const Duration(seconds: 6), onTimeout: () => tr('The host didn’t answer.'));
    // A host of an earlier version pays no attention to it.
    if (err == null && identical(ws, _ws)) _sendMyPicture();
    return err;
  }

  /// The connection to the host broke, and is being made again.
  bool get reconnecting => _reconnecting;
  bool _reconnecting = false;

  /// Changes when the reconnecting that is running is no longer wanted.
  int _attempt = 0;

  /// How long to wait before each try, about a minute in all.
  @visibleForTesting
  List<Duration> reconnectWaits = [for (final s in const [0, 1, 2, 3, 5, 8, 10, 15, 15]) Duration(seconds: s)];

  /// The connection [ws] is gone without the host having ended the Jam: a
  /// phone's system closes those of an app in the background, or the Wi-Fi
  /// was away for a moment.
  void _lost(WebSocket ws) {
    // A connection left behind closes late: it isn't this Jam's.
    if (!identical(ws, _ws) || role != JamRole.guest) return;
    _ws = null;
    ws.close().ignore();
    _endRequests();
    unawaited(_reconnect());
  }

  Future<void> _reconnect() async {
    final attempt = ++_attempt;
    bool wanted() => !_disposed && role == JamRole.guest && attempt == _attempt;
    if (!_reconnecting) {
      _reconnecting = true;
      notifyListeners();
    }
    for (final wait in reconnectWaits) {
      await Future<void>.delayed(wait);
      if (!wanted()) return;
      final WebSocket ws;
      try {
        final at = _hostAddress!.uri;
        final url = _resumeKey == null ? at : at.replace(queryParameters: {...at.queryParameters, 'r': _resumeKey});
        ws = await WebSocket.connect(url.toString()).timeout(const Duration(seconds: 6));
      } catch (_) {
        continue;
      }
      if (!wanted()) return ws.close().ignore();
      final err = await _greet(ws);
      if (!wanted()) return identical(ws, _ws) ? null : ws.close().ignore();
      if (err == null) {
        _reconnecting = false;
        notifyListeners();
        if (ws.readyState != WebSocket.open) _lost(ws);
        return;
      }
      _ws = null;
      ws.close().ignore();
    }
    // In the background nothing is given up: it is tried again when you return.
    if (_foreground) _guestEnded(tr('The connection to the Jam was lost.'));
  }

  bool _foreground = true;

  /// Arion was left or came back. Only what broke meanwhile is mended.
  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (!value || role != JamRole.guest) return;
    if (_reconnecting) {
      // Not while a greeting is under way: it is about to be answered.
      if (_ws == null) unawaited(_reconnect());
      return;
    }
    // The host says where it is every few seconds while it has a song. Not
    // hearing that, the connection is dead though nothing has said so.
    final ws = _ws, back = DateTime.now();
    if (ws == null || nowPlaying == null) return;
    Timer(const Duration(seconds: 5), () {
      if (_foreground && _heardAt.isBefore(back)) _lost(ws);
    });
  }

  /// Plays the Jam's music on this device too, in step with the host (or
  /// stops doing so). Only the host's playing and pausing is shared: pausing
  /// here silences only this device.
  void setListenHere(bool on) {
    if (on == listenHere || role == JamRole.off && _ws == null) return;
    if (on) {
      _follower = JamFollower(
        player: player,
        resolve: _own,
        onAvailable: (t) {
          if (cantPlay == null) return;
          cantPlay = null;
          notifyListeners();
        },
        onUnavailable: (t) {
          cantPlay = t;
          notifyListeners();
          onNotice?.call(t.file ? tr('“{0}” is a file on the host’s device, and the host doesn’t share files, so it can’t play here', [t.title]) : tr('None of your sources has “{0}”, so it can’t play here', [t.title]));
        },
      )..start();
      final s = _hostMs, at = _hostAt;
      if (s != null && at != null) {
        // Where the host is by now, not where it was when last heard.
        final late = playing ? (DateTime.now().difference(at).inMilliseconds * _hostRate).round() : 0;
        _follower!.onHost(now: nowPlaying, playing: playing, positionMs: s + late, rate: _hostRate);
      }
    } else {
      final f = _follower;
      _follower = null;
      cantPlay = null;
      unawaited(f?.stop());
    }
    notifyListeners();
  }

  /// The host's place in the song, and when this was heard.
  int? _hostMs;
  DateTime? _hostAt;

  /// This device's own copy of one of the Jam's songs: by its id where that
  /// source is here too, else the best match by title, artist and length.
  Future<Track?> _own(JamTrack t) async {
    if (t.track case final same? when _playsHere(same)) return same;
    if (t.original case final original?) {
      final source = await _own(original);
      if (source == null) return null;
      // One made from the host's own file lasts as long as the Jam.
      return Track(
        id: source.fromJamHost ? '${Track.jamHostPrefix}${t.id}' : t.id,
        origin: TrackOrigin.remix,
        title: t.title,
        artist: t.artist,
        album: 'Remixes',
        artUrl: t.artUrl ?? source.artUrl,
        duration: t.durationMs == null ? null : Duration(milliseconds: t.durationMs!),
        remix: Remix(source, RemixFx.fromJson(t.fx)),
      );
    }
    // A station or an episode is that one or nothing.
    if (t.kind != null) return null;
    // One of the host's own files is played straight from the host.
    if (t.file) {
      if (!canShareFiles) return null;
      return Track(
        id: '${Track.jamHostPrefix}${t.id}',
        title: t.title,
        artist: t.artist,
        duration: t.durationMs == null ? null : Duration(milliseconds: t.durationMs!),
        origin: TrackOrigin.link,
        uri: _songUri({'id': t.id, 'key': _fileKey!}).toString(),
        artUrl: t.artUrl,
      );
    }
    if (LocalUpload.isLink(t.page)) {
      return _uploaded(t.page!, t.title, t.artist, t.durationMs == null ? null : Duration(milliseconds: t.durationMs!)).copyWith(artUrl: t.artUrl);
    }
    Track? found;
    try {
      found = await _byId(t.id, t.page, t.title, t.artist, t.durationMs);
    } catch (_) {
      found = null;
    }
    if (found == null) {
      try {
        found = await _matchOnline('${t.artist.trim()} - ${t.title.trim()}', t.id, t.durationMs != null && t.durationMs! > 0 ? Duration(milliseconds: t.durationMs!) : null);
      } catch (_) {
        found = null;
      }
    }
    return found != null && found.artUrl == null && t.artUrl != null ? found.copyWith(artUrl: t.artUrl) : found;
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
        _hostVersion = m['v'] is int ? m['v'] as int : 1;
        hostName = m['host'] is String ? _shortName(m['host'] as String) : '';
        if (m['key'] case final String key) _fileKey = key;
        if (m['resume'] case final String key) _resumeKey = key;
        nowPlaying = JamTrack.fromJson(m['now']);
        onAir = switch (m['onAir']) { final String title when title.trim().isNotEmpty && title.length <= 300 => title, _ => null };
        upNext = [for (final x in (m['up'] is List ? m['up'] as List : const [])) ?JamTrack.fromJson(x)];
        moreCount = m['more'] is int ? m['more'] as int : 0;
        others = [for (final x in (m['guests'] is List ? m['guests'] as List : const [])) '$x'];
        _otherIds = [for (final x in (m['ids'] is List ? m['ids'] as List : const [])) if (x is int) x];
        if (m['nameless'] is List) _nameless..clear()..addAll((m['nameless'] as List).whereType<int>());
        hostAllowsControl = (m['control'] ?? m['skip']) != false;
        mine = {for (final x in (m['mine'] is List ? m['mine'] as List : const [])) '$x'};
        _hostMs = m['pos'] is int ? m['pos'] as int : 0;
        _hostRate = _rateIn(m);
        _hostAt = DateTime.now();
        // A song that can play after all, or another one, ends the old notice.
        if (cantPlay != null && nowPlaying?.id != cantPlay!.id) cantPlay = null;
        _follower?.onHost(now: nowPlaying, playing: playing, positionMs: _hostMs!, rate: _hostRate);
        if (role == JamRole.guest) notifyListeners();
        return true;
      case 'picture':
        final id = m['id'];
        if (id is int) {
          _setPicture(id, readProfilePicture(m['jpg']));
          notifyListeners();
        }
      case 'pos':
        final id = m['id'], ms = m['ms'];
        if (id is String && ms is int) {
          // Kept even while this device isn't listening, for when it starts.
          if (nowPlaying?.id == id) {
            final was = playing, at = _hostMs;
            playing = m['playing'] == true;
            _hostMs = ms;
            _hostRate = _rateIn(m);
            _hostAt = DateTime.now();
            // Paused, nothing else redraws the place in the song.
            if (was != playing || !playing && at != ms) notifyListeners();
          }
          _follower?.onPosition(id: id, playing: m['playing'] == true, positionMs: ms, rate: _rateIn(m));
        }
      case 'results':
        final c = _pending.remove(m['id']);
        c?.complete([for (final x in (m['items'] is List ? m['items'] as List : const [])) ?JamTrack.fromJson(x)]);
      case 'found':
        _finding.remove(m['id'])?.complete(m['ok'] == true);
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

  /// Whether files can go between this guest and the host.
  bool get canShareFiles => files != null && _fileKey != null;

  Uri _songUri(Map<String, String> query) =>
      Uri(scheme: 'http', host: _hostAddress!.host, port: _hostAddress!.port, path: '/jam/song', queryParameters: query);

  /// Sends one of your files into the host's queue.
  Future<bool> sendSong(Track t, {bool next = false, bool now = false, String? op}) async {
    if (!canShareFiles || !working.add(t.id)) return false;
    notifyListeners();
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final file = File(t.path!);
      final request = await http.postUrl(_songUri({'name': file.uri.pathSegments.last, if (next) 'next': '1', if (now) 'now': '1', 'op': ?op}));
      request.headers.set('x-jam-key', _fileKey!);
      request.contentLength = file.lengthSync();
      await request.addStream(file.openRead());
      final response = await request.close().timeout(const Duration(minutes: 2));
      await response.drain<void>();
      return response.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    } finally {
      http.close(force: true);
      working.remove(t.id);
      if (!_disposed) notifyListeners();
    }
  }

  /// Keeps a copy of one of the host's songs, liked.
  Future<bool> saveSong(JamTrack t) async {
    if (!canShareFiles || !t.file || isSaved(t) || working.contains(t.id)) return false;
    final copy = await _copy(t.id);
    if (copy == null) return false;
    files!.user.like(copy);
    if (!_disposed) notifyListeners();
    return true;
  }

  /// A copy in your library of [t], one of the host's own files; null when it
  /// can't be had (any more).
  Future<Track?> keepCopy(Track t) async =>
      !t.fromJamHost || !canShareFiles ? null : _copy(t.id.substring(Track.jamHostPrefix.length));

  final _copying = <String, Future<Track?>>{};

  /// Asked for twice, a song is still fetched once.
  Future<Track?> _copy(String id) => _copying[id] ??= _fetchCopy(id).whenComplete(() {
    _copying.remove(id);
  });

  Future<Track?> _fetchCopy(String id) async {
    final user = files!.user, ws = _ws;
    if (user.hostCopy('${Track.jamHostPrefix}$id') case final copy?) {
      _copiedIds.add(id);
      return copy;
    }
    working.add(id);
    notifyListeners();
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final request = await http.getUrl(_songUri({'id': id}));
      request.headers.set('x-jam-key', _fileKey!);
      final response = await request.close().timeout(const Duration(seconds: 20));
      final name = JamFiles.safeName(Uri.decodeComponent(response.headers.value('x-jam-name') ?? ''));
      if (response.statusCode != HttpStatus.ok || name == null) return null;
      final copy = await files!.save(response, name);
      if (copy == null) return null;
      user.noteHostCopy('${Track.jamHostPrefix}$id', copy);
      // Not for another Jam you are in by now.
      if (identical(ws, _ws)) _copiedIds.add(id);
      return copy;
    } catch (_) {
      return null;
    } finally {
      http.close(force: true);
      working.remove(id);
      if (!_disposed) notifyListeners();
    }
  }

  /// Puts a song from anywhere in the app into the Jam: your own file is
  /// sent over, any other is looked up by the host. A file that can't be sent
  /// goes as the online song it is, else as its upload link. False when it
  /// didn't work.
  /// Null when no answer came: it may or may not have been added.
  Future<bool?> addFromAnywhere(Track t, {bool next = false, bool now = false}) async {
    final ws = _ws;
    if (ws == null || (t.isRadio || t.isPodcast) && !takesAll) return false;
    if (t.isLocal && t.path != null) {
      // Already on its way: that one answers.
      if (working.contains(t.id)) return false;
      // The same for every way it is sent: the host adds it once.
      final op = 'op${++_req}';
      if (await sendSong(t, next: next, now: now, op: op)) return true;
      if (!identical(ws, _ws)) return null;
      final online = onlineCopy?.call(t);
      if (online != null) {
        final found = await _askHost(ws, online, next: next, now: now, op: op);
        // No answer at all: it may still be added, so nothing more is sent.
        if (found != false) return found;
        if (!identical(ws, _ws)) return false;
      }
      final link = uploadLink?.call(t);
      if (link != null) return _askHost(ws, t, link: link, next: next, now: now, op: op);
      // Never matched online: the host can still search by title and artist.
      return online == null ? _askHost(ws, t, next: next, now: now, op: op) : false;
    }
    return _askHost(ws, t, next: next, now: now);
  }

  Future<bool?> _askHost(WebSocket ws, Track t, {String? link, String? op, required bool next, required bool now}) async {
    final id = ++_req;
    final c = Completer<bool?>();
    _finding[id] = c;
    ws.add(jsonEncode({
      't': 'find',
      'id': id,
      'title': t.rawTitle,
      'artist': t.rawArtist == 'Unknown artist' ? '' : t.rawArtist,
      // The song's own id and page, so the host can get exactly this one.
      if (!t.isLocal && t.id.length <= 100) 'tid': t.id,
      if (!t.isLocal && !_privateEpisode(t) && t.pageUrl != null && t.pageUrl!.length <= 300) 'page': t.pageUrl,
      'kind': ?JamTrack._kindOf(t),
      'link': ?link,
      'op': ?op,
      // An earlier version doesn't read a message this long.
      if (takesAll) 'track': ?_asSent(t),
      if (t.duration != null) 'ms': t.duration!.inMilliseconds,
      if (next) 'next': true,
      if (now) 'now': true,
    }));
    return c.future.timeout(const Duration(seconds: 40), onTimeout: () {
      _finding.remove(id);
      return null;
    });
  }

  String get _noAnswer => tr('No answer from the host: check the queue to see whether it was added');

  /// "Add to queue" and "Play next" while you are a guest: they go to the Jam,
  /// in order. Whatever couldn't be added is reported at the end.
  Future<void> addAllFromAnywhere(List<Track> tracks, {bool next = false}) async {
    var failed = 0, unsure = false;
    // "Play next" puts each song right after the current one, so the last
    // goes first.
    for (final t in next ? tracks.reversed : tracks) {
      if (role != JamRole.guest) return;
      final added = await addFromAnywhere(t, next: next);
      if (added == false) failed++;
      unsure = unsure || added == null;
    }
    if (unsure && role == JamRole.guest) onNotice?.call(_noAnswer);
    if (failed > 0) {
      onNotice?.call(failed == 1 && tracks.length == 1 ? tr('Couldn’t add that song to the Jam') : tr('Couldn’t add {0} songs to the Jam', ['$failed']));
    }
  }

  /// Tapping a song while in a Jam: it plays now if the host lets guests
  /// change what's playing, otherwise it goes to the end of the queue.
  Future<void> playFromAnywhere(Track t) async {
    final allowed = hostAllowsControl;
    final ok = await addFromAnywhere(t, now: allowed);
    if (ok == null) {
      onNotice?.call(_noAnswer);
    } else if (!ok) {
      onNotice?.call(tr('Couldn’t add that song to the Jam'));
    } else if (!allowed) {
      onNotice?.call(tr('Added to the Jam queue. The host doesn’t let guests change what’s playing.'));
    }
  }

  /// Pauses or plays the Jam for everyone, shown here at once.
  void toggle() {
    if (!canControl || _ws == null) return;
    _hostMs = position.inMilliseconds;
    _hostAt = DateTime.now();
    playing = !playing;
    _ws!.add(jsonEncode({'t': playing ? 'resume' : 'pause'}));
    notifyListeners();
  }

  void previous() {
    if (canControl) _ws?.add(jsonEncode({'t': 'previous'}));
  }

  void seek(Duration to) {
    final now = nowPlaying;
    if (!canControl || _ws == null || now == null) return;
    _hostMs = to.inMilliseconds;
    _hostAt = DateTime.now();
    _ws!.add(jsonEncode({'t': 'seek', 'id': now.id, 'ms': _hostMs}));
    notifyListeners();
  }

  Map<String, Object?> _about(String what, JamTrack t) => {'t': what, 'id': t.id, 'n': ?t.entry};

  void playNow(JamTrack t) => _ws?.add(jsonEncode(_about('play', t)));

  /// Moves an upcoming song to place [to] in the queue (0 is next).
  void moveSong(JamTrack t, int to) {
    if (_ws == null) return;
    _ws!.add(jsonEncode({..._about('move', t), 'to': to}));
    // In its new place at once, not only when the host answers.
    final from = upNext.lastIndexWhere((x) => x.id == t.id && x.entry == t.entry);
    if (from < 0 || to < 0 || to >= upNext.length) return;
    final list = [...upNext];
    list.insert(to, list.removeAt(from));
    upNext = list;
    notifyListeners();
  }

  void addSong(JamTrack t) => _ws?.add(jsonEncode({'t': 'add', 'id': t.id}));
  void skip() => _ws?.add(jsonEncode({'t': 'skip'}));
  void removeSong(JamTrack t) => _ws?.add(jsonEncode(_about('remove', t)));

  void _closeGuest() {
    final ws = _ws;
    _ws = null;
    _attempt++;
    _reconnecting = false;
    final f = _follower;
    _follower = null;
    cantPlay = null;
    unawaited(f?.stop());
    _endRequests();
    try {
      ws?.close();
    } catch (_) {
      // Already closed.
    }
  }

  /// What was asked of the host gets no answer any more.
  void _endRequests() {
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete(const []);
    }
    _pending.clear();
    for (final c in _finding.values) {
      if (!c.isCompleted) c.complete(null);
    }
    _finding.clear();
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
      _tick?.cancel();
      for (final p in _peers.values.toList()) {
        _send(p, {'t': 'closed'});
        try {
          await p.socket.close();
        } catch (_) {
          // Already closed.
        }
      }
      _peers.clear();
      _away.clear();
      _found.clear();
      _entries = [];
      _public.clear();
      _publicIds.clear();
      await files?.clear(playing: player.current?.id);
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
