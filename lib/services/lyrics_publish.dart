import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'lyrics.dart';

/// Metadata of the actual recording, not its approximate search query.
class LyricsSubmission {
  const LyricsSubmission({required this.title, required this.artist, required this.album,
    required this.duration, required this.plain, required this.synced, required this.instrumental});

  final String title, artist, album, plain;
  final Duration duration;
  final String? synced;
  final bool instrumental;

  bool get valid => title.trim().isNotEmpty && artist.trim().isNotEmpty && album.trim().isNotEmpty &&
      duration > Duration.zero && title.length <= 500 && artist.length <= 500 && album.length <= 500 &&
      plain.length < 500000 && (synced?.length ?? 0) < 500000 &&
      (instrumental || plain.trim().isNotEmpty && _validTimes);

  bool get _validTimes {
    if (synced == null) return true;
    final lines = Lyrics.parseLrc(synced!);
    return lines.isNotEmpty && lines.every((l) => l.time <= duration);
  }

  Map<String, Object> get body => {
    'trackName': title.trim(), 'artistName': artist.trim(), 'albumName': album.trim(),
    'duration': duration.inMilliseconds / 1000,
    'plainLyrics': instrumental ? '' : plain,
    'syncedLyrics': instrumental ? '' : synced ?? '',
  };
}

class LyricsPublisher {
  LyricsPublisher({http.Client? client}) : _client = client ?? http.Client(), _ownClient = client == null;
  final http.Client _client;
  final bool _ownClient;
  static const _api = 'https://lrclib.net/api';
  static const _headers = {'User-Agent': 'Arion (https://github.com/BakuretsuBaka/Arion)'};

  void close() {
    if (_ownClient) _client.close();
  }

  void _check(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final retry = response.headers['retry-after'];
      throw HttpException('LRCLIB HTTP ${response.statusCode}${retry == null ? '' : ' (Retry-After: $retry)'}');
    }
  }

  /// LRCLIB's exact lookup, with recording metadata and duration. No writes.
  Future<({bool exists, bool wordSynced})> existing(LyricsSubmission entry) async {
    if (!entry.valid) throw ArgumentError('Invalid recording metadata or lyrics');
    final r = await _client.get(Uri.parse('$_api/get').replace(queryParameters: {
      'track_name': entry.title.trim(), 'artist_name': entry.artist.trim(),
      'album_name': entry.album.trim(), 'duration': '${(entry.duration.inMilliseconds / 1000).round()}',
    }), headers: _headers).timeout(const Duration(seconds: 15));
    if (r.statusCode == 404) return (exists: false, wordSynced: false);
    _check(r);
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return (exists: true, wordSynced: j['hasWordSync'] == true);
  }

  /// Called only following an explicit, reviewed user submission.
  Future<void> publish(LyricsSubmission entry, {bool Function()? maySend}) async {
    if (!entry.valid) throw ArgumentError('Invalid recording metadata or lyrics');
    final response = await _client.post(Uri.parse('$_api/request-challenge'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    _check(response);
    final doc = jsonDecode(response.body) as Map<String, dynamic>;
    final prefix = doc['prefix'], target = doc['target'];
    if (prefix is! String || target is! String || prefix.isEmpty || prefix.length > 200 ||
        prefix.contains(':') || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(target)) {
      throw const FormatException('Invalid LRCLIB challenge');
    }
    final token = await _solve(prefix, target);
    if (maySend != null && !maySend()) throw const HttpException('Publishing is disabled or offline');
    final r = await _client.post(Uri.parse('$_api/publish'), headers: {
      ..._headers, 'Content-Type': 'application/json', 'X-Publish-Token': token,
    }, body: jsonEncode(entry.body)).timeout(const Duration(seconds: 30));
    _check(r);
  }
}

/// Top-level isolate entry prevents capturing the HTTP client or widget tree.
Future<String> _solve(String prefix, String target) => Isolate.run(() => solveLyricsChallenge(prefix, target));

/// LRCLIB hashes prefix + decimal nonce (no colon); only the returned token
/// uses a colon. Compare the 32 bytes as unsigned big-endian integers.
String solveLyricsChallenge(String prefix, String hex, {Duration timeout = const Duration(minutes: 3)}) {
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) throw const FormatException('Invalid challenge target');
  final target = [for (var i = 0; i < 64; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
  final watch = Stopwatch()..start();
  for (var nonce = 0; ; nonce++) {
    if (nonce % 1024 == 0 && watch.elapsed >= timeout) throw const HttpException('LRCLIB challenge timed out');
    final digest = sha256.convert(utf8.encode('$prefix$nonce')).bytes;
    var valid = true;
    for (var i = 0; i < target.length; i++) {
      if (digest[i] == target[i]) continue;
      valid = digest[i] < target[i];
      break;
    }
    if (valid) return '$prefix:$nonce';
  }
}
