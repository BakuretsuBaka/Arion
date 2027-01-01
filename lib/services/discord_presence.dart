import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'arion_server.dart';
import '../core/track.dart';
import '../sources/direct_link.dart';
import 'player.dart';
import 'archive_upload.dart';
import 'settings.dart';
import 'song_details.dart';
import 'songlink.dart';
import 'sharing.dart' show hasSongCode, songCode;

/// A way to talk to the Discord app on this computer.
abstract class DiscordConnection {
  void send(List<int> bytes);

  /// Completes when Discord has accepted the handshake: it ignores anything
  /// sent before.
  Future<void> get ready;

  /// Completes when Discord closes the connection.
  Future<void> get closed;
  void close();
}

/// Shows what is playing on your Discord profile ("Listening to Arion"), by
/// talking to the Discord app on the same computer. On unless you turn it off.
/// Nothing leaves the computer except through Discord itself.
class DiscordPresence {
  DiscordPresence(
    this.player,
    this.settings, {
    this.clientId = applicationId,
    Future<DiscordConnection?> Function(String clientId)? connect,
    DateTime Function()? clock,
    this.minGap = const Duration(seconds: 5),
    this.retryEvery = const Duration(seconds: 25),
    SongDetails? details,
  })  : _connect = connect ?? _connectLocal,
        _details = details ?? SongDetails.shared,
        _now = clock ?? DateTime.now {
    player.addListener(_changed);
    settings.addListener(_changed);
    // A link made while the song plays is shown too.
    player.user.addListener(_changed);
    player.positionListenable.addListener(_tick);
    _changed();
  }

  /// Arion's application on Discord's developer portal. Not a secret.
  static const applicationId = '1581042723467829321';

  final PlayerService player;
  final SettingsService settings;
  final String clientId;
  final Future<DiscordConnection?> Function(String clientId) _connect;
  final DateTime Function() _now;
  final SongDetails _details;

  DiscordConnection? _connection;
  bool _connecting = false;
  DateTime _retryAfter = DateTime(0);
  Timer? _debounce;
  String? _shown;
  Duration _expected = Duration.zero;
  DateTime _expectedAt = DateTime(0);
  int _nonce = 0;

  static const _fallbackArt = 'arion';
  static String get _getArion => '${ArionServer.base}/';

  /// The page others can listen to [track] on, or null: for your own files
  /// only the [ownLink] remembered for them, and never an address that may
  /// hold a key to something private.
  static String? _listenLink(Track track, String? ownLink, {Track? original, bool arion = false}) {
    final remix = track.remix;
    // A remix leads to its original's page, always through an Arion link: no
    // other plays it as it sounds.
    final url = _pageLink(original ?? remix?.source ?? track, ownLink);
    // The song.link page where that setting covers the song.
    if ((!arion && remix == null) || !hasSongCode(track)) return remix == null ? SongLink.share(url) : null;
    // Only an address that may be shown goes into the code.
    final code = songCode(track, url);
    if (code.length <= 512) return code;
    if (remix == null) return url;
    final bare = songCode(track, null);
    return bare.length <= 512 ? bare : null;
  }

  static String? _pageLink(Track track, String? ownLink) {
    // The song itself where its site has no page per song.
    final url = track.isLocal ? ownLink : publicSongLink(track);
    if (url == null || url.length > 512) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http') || uri.userInfo.isNotEmpty) return null;
    if (DirectLink.ownNetwork.hasMatch(uri.host)) return null;
    if (track.origin == TrackOrigin.link && uri.hasQuery) return null;
    return url;
  }

  /// What to show for [track], or null for nothing: only a song that is
  /// playing, and not a station or a podcast.
  static Map<String, Object?>? activityFor(Track? track, {required bool playing, required Duration position, required Duration duration, required DateTime now, bool buttons = true, String? ownLink, Track? original, bool arionLink = false}) {
    if (track == null || !playing || track.isRadio || track.isPodcast) return null;
    String clip(String s) {
      final t = s.trim();
      final out = t.runes.length > 120 ? '${String.fromCharCodes(t.runes.take(119))}…' : t;
      // Discord wants at least two characters.
      return out.runes.length < 2 ? '$out ' : out;
    }

    final art = track.artUrl;
    final listen = _listenLink(track, ownLink, original: original, arion: arionLink);
    final start = now.subtract(position).millisecondsSinceEpoch;
    return {
      'type': 2, // Listening
      'details': clip(track.title),
      'state': clip(track.artist),
      'assets': {
        'large_image': art != null && art.startsWith('https://') && art.length <= 256 ? art : _fallbackArt,
        if (track.album != 'Unknown album' && !track.albumIsPlaceholder && track.album.trim().length > 1) 'large_text': clip(track.shownAlbum),
      },
      // Two at most. Discord shows them to others, not on your own profile.
      if (buttons) 'buttons': [
        if (listen != null) {'label': 'Listen to this song', 'url': listen},
        {'label': 'Get Arion', 'url': _getArion},
      ],
      'timestamps': {
        'start': start,
        if (duration > Duration.zero) 'end': start + duration.inMilliseconds,
      },
    };
  }

  /// One message for Discord: [op] and a JSON body.
  static Uint8List frame(int op, Object body) {
    final json = utf8.encode(jsonEncode(body));
    final out = ByteData(8 + json.length)
      ..setInt32(0, op, Endian.little)
      ..setInt32(4, json.length, Endian.little);
    return Uint8List.view(out.buffer)..setRange(8, 8 + json.length, json);
  }

  bool _force = false;

  /// Looks again soon. A timer already waiting is kept, not restarted: the
  /// player reports something many times a second, and starting over each
  /// time would never get to show anything.
  void _changed({bool force = false}) {
    _force = _force || force;
    _debounce ??= Timer(const Duration(milliseconds: 500), () {
      final forced = _force;
      _debounce = null;
      _force = false;
      _update(force: forced);
    });
  }

  /// A jump in the position (seeking) is shown too; plain playing is not.
  void _tick() {
    if (_shown == null || !player.playing) return;
    final expected = _expected + _now().difference(_expectedAt);
    if ((player.position - expected).abs() > const Duration(seconds: 3)) _changed(force: true);
  }

  Timer? _again;
  final Duration retryEvery;

  DateTime _sentAt = DateTime(0);

  /// Discord allows only a few updates in a short time.
  final Duration minGap;

  /// The web picture of the online song a file of yours was matched with,
  /// which Discord can show where the file's own it can't.
  String? _matchedArt(Track track) {
    if (!track.isLocal) return null;
    final art = player.user.onlineCopy(track)?.artUrl;
    final uri = art == null ? null : Uri.tryParse(art);
    return uri == null || uri.scheme != 'https' || DirectLink.ownNetwork.hasMatch(uri.host) ? null : art;
  }

  /// The link of a file of yours: the one met online, else one from an upload
  /// you made while that still works. Nothing is uploaded from here.
  String? _ownLink(Track track) =>
      player.user.ownLink(track.id) ??
      (track.isLocal && settings.localLinkHours != 0
          ? switch (player.user.uploadLink(track.id)) { final link? => ArchiveUpload.pageFor(link), null => null }
          : null);

  /// The song as the app shows it: the album and tags you edited or the
  /// download brought, and, for a song that has no cover of its own (or only
  /// the artist's photo, or one that is only inside its file, which Discord
  /// can't show), the one found from another source. Asked for once;
  /// it is shown as soon as it arrives.
  Track? _asShown(Track? track) {
    if (track == null) return null;
    var shown = player.user.resolveForDisplay(track);
    if (_matchedArt(shown) case final art?) shown = shown.copyWith(artUrl: art);
    if (SongDetails.needsWebCover(shown)) {
      final found = _details.knownCover(shown);
      if (found != null) {
        shown = shown.copyWith(artUrl: found);
      } else {
        unawaited(_details.listCover(shown).then((url) {
          if (url != null) _changed();
        }, onError: (Object _) {}));
      }
    }
    return shown;
  }

  Future<void> _update({bool force = false}) async {
    final current = player.current;
    // For a remix the links are its original's, where that is now.
    final original = current?.remix == null ? null : player.user.sourceOf(current!);
    final activity = settings.discordPresence
        ? activityFor(_asShown(current), playing: player.playing, position: player.position, duration: player.duration, now: _now(), buttons: settings.discordButtons, arionLink: settings.shareArionLinks,
            original: original, ownLink: current == null ? null : _ownLink(original ?? current))
        : null;
    if (activity == null && _shown == null && _connection == null) return;
    // What is shown, without the clock: sent again only when it changes (a new
    // song, its picture arriving late, pausing) or after a seek.
    final key = activity == null ? null : jsonEncode({...activity}..remove('timestamps'));
    if (!force && key != null && key == _shown && _connection != null) return;
    final wait = _sentAt.add(minGap).difference(_now());
    if (wait > Duration.zero) {
      // Too soon after the last one: do it as soon as it is allowed.
      _force = _force || force;
      _debounce ??= Timer(wait, () {
        final forced = _force;
        _debounce = null;
        _force = false;
        _update(force: forced);
      });
      return;
    }
    _sentAt = _now();
    _expected = player.position;
    _expectedAt = _now();
    if (activity == null) {
      if (_shown != null) _send({'cmd': 'SET_ACTIVITY', 'args': {'pid': pid}});
      _shown = null;
      if (!settings.discordPresence) _disconnect();
      return;
    }
    if (!await _ready()) {
      // Discord may be started while the song plays.
      _again ??= Timer(retryEvery, () {
        _again = null;
        _changed();
      });
      return;
    }
    _send({'cmd': 'SET_ACTIVITY', 'args': {'pid': pid, 'activity': activity}});
    _shown = key;
  }

  Future<bool> _ready() async {
    if (_connection != null) return true;
    if (_connecting || _now().isBefore(_retryAfter)) return false;
    _connecting = true;
    DiscordConnection? opened;
    try {
      final connection = opened = await _connect(clientId);
      if (connection == null) {
        // Discord isn't running: look again later, not on every change.
        _retryAfter = _now().add(const Duration(seconds: 20));
        return false;
      }
      connection.send(frame(0, {'v': 1, 'client_id': clientId}));
      await connection.ready.timeout(const Duration(seconds: 5));
      _connection = connection;
      connection.closed.whenComplete(() {
        if (identical(_connection, connection)) {
          _connection = null;
          _shown = null;
          _retryAfter = _now().add(const Duration(seconds: 5));
          _again ??= Timer(retryEvery, () {
            _again = null;
            _changed();
          });
        }
      });
      return true;
    } catch (e) {
      debugPrint('Could not reach Discord: ${e.runtimeType}');
      if (!identical(opened, _connection)) opened?.close();
      _disconnect();
      _retryAfter = _now().add(const Duration(seconds: 20));
      return false;
    } finally {
      _connecting = false;
    }
  }

  void _send(Map<String, Object?> command) {
    try {
      _connection?.send(frame(1, {...command, 'nonce': '${++_nonce}'}));
    } catch (_) {
      _disconnect();
    }
  }

  void _disconnect() {
    final c = _connection;
    _connection = null;
    _shown = null;
    c?.close();
  }

  void dispose() {
    _debounce?.cancel();
    _again?.cancel();
    player.removeListener(_changed);
    player.user.removeListener(_changed);
    settings.removeListener(_changed);
    player.positionListenable.removeListener(_tick);
    if (_shown != null) _send({'cmd': 'SET_ACTIVITY', 'args': {'pid': pid}});
    _disconnect();
  }

  // ---- finding Discord ----
  /// Where Discord listens on this computer, in the order to try.
  static List<String> socketPaths(Map<String, String> env, {required bool windows}) {
    if (windows) return [for (var i = 0; i < 10; i++) r'\\.\pipe\discord-ipc-' '$i'];
    final bases = <String>{
      for (final key in const ['XDG_RUNTIME_DIR', 'TMPDIR', 'TMP', 'TEMP'])
        if (env[key] case final dir? when dir.isNotEmpty) dir.endsWith('/') ? dir.substring(0, dir.length - 1) : dir,
      '/tmp',
    };
    return [
      for (final base in bases)
        for (final sub in const ['', '/app/com.discordapp.Discord', '/snap.discord'])
          for (var i = 0; i < 10; i++) '$base$sub/discord-ipc-$i',
    ];
  }

  /// A connection to the Discord socket at [path].
  @visibleForTesting
  static Future<DiscordConnection> connectSocket(String path) async =>
      _SocketConnection(await Socket.connect(InternetAddress(path, type: InternetAddressType.unix), 0, timeout: const Duration(seconds: 2)));

  static Future<DiscordConnection?> _connectLocal(String clientId) async {
    if (Platform.isWindows) {
      for (final path in socketPaths(const {}, windows: true)) {
        try {
          final file = File(path).openSync(mode: FileMode.append);
          return _PipeConnection(file);
        } on FileSystemException {
          continue;
        }
      }
      return null;
    }
    for (final path in socketPaths(Platform.environment, windows: false)) {
      if (!File(path).existsSync()) continue;
      try {
        return await connectSocket(path);
      } on Exception {
        continue;
      }
    }
    return null;
  }
}

class _SocketConnection implements DiscordConnection {
  _SocketConnection(this._socket) {
    _socket.listen(_read, onDone: _finish, onError: (_) => _finish(), cancelOnError: true);
  }
  final Socket _socket;
  final _done = Completer<void>();
  final _ready = Completer<void>();
  final _buffer = BytesBuilder();

  void _finish() {
    if (!_ready.isCompleted) _ready.completeError(const SocketException('Discord closed the connection'));
    if (!_done.isCompleted) _done.complete();
  }

  /// Discord's messages: only its "ready" is waited for.
  void _read(List<int> chunk) {
    _buffer.add(chunk);
    for (;;) {
      final bytes = _buffer.toBytes();
      if (bytes.length < 8) return;
      final header = ByteData.sublistView(bytes, 0, 8);
      final length = header.getInt32(4, Endian.little);
      if (length < 0 || length > 1 << 20) return _finish();
      if (bytes.length < 8 + length) return;
      try {
        final op = header.getInt32(0, Endian.little);
        final body = jsonDecode(utf8.decode(bytes.sublist(8, 8 + length)));
        if (op == 3) {
          // Discord checks now and then that Arion is still there.
          _socket.add(DiscordPresence.frame(4, body as Object));
        } else if (op == 2) {
          _finish();
          _socket.destroy();
        } else if (body is Map && body['evt'] == 'READY' && !_ready.isCompleted) {
          _ready.complete();
        }
      } on FormatException {
        // Not something to wait for.
      }
      _buffer.clear();
      _buffer.add(bytes.sublist(8 + length));
    }
  }

  @override
  Future<void> get ready => _ready.future;

  @override
  void send(List<int> bytes) => _socket.add(bytes);
  @override
  Future<void> get closed => _done.future;
  @override
  void close() {
    _socket.destroy();
    if (!_done.isCompleted) _done.complete();
  }
}

/// Windows: Discord listens on a named pipe, written to like a file.
class _PipeConnection implements DiscordConnection {
  _PipeConnection(this._file);
  final RandomAccessFile _file;
  final _done = Completer<void>();

  /// The pipe is only written to, so Discord's answer can't be seen: give it a moment.
  @override
  Future<void> get ready => Future<void>.delayed(const Duration(seconds: 1));

  @override
  void send(List<int> bytes) {
    try {
      _file
        ..writeFromSync(bytes)
        ..flushSync();
    } on FileSystemException {
      close();
      rethrow;
    }
  }

  @override
  Future<void> get closed => _done.future;
  @override
  void close() {
    try {
      _file.closeSync();
    } on FileSystemException {
      // Already gone.
    }
    if (!_done.isCompleted) _done.complete();
  }
}
