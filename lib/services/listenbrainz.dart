import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/track.dart';
import '../sources/source.dart' show httpClient, userAgent;
import 'settings.dart';

/// Sends what you listen to to your ListenBrainz account, once you have given
/// its user token. A listen that can't be sent waits for the next one.
class ListenBrainz {
  ListenBrainz(this.settings, {http.Client? client}) : _client = client;

  final SettingsService settings;
  final http.Client? _client;
  Future<void> _queue = Future.value();

  static const _api = 'https://api.listenbrainz.org/1';
  static const _keep = 2000;

  /// How many go in one request; ListenBrainz takes up to 1000.
  static const _batch = 500;

  http.Client get _http => _client ?? httpClient;

  Map<String, String> _headers(String token) =>
      {'Authorization': 'Token $token', 'Content-Type': 'application/json', 'User-Agent': userAgent};

  bool get _on => settings.listenBrainzToken.isNotEmpty && !settings.offlineMode;

  /// The account a token belongs to; null when it is no token.
  Future<String?> userOf(String token) async {
    final res = await _http.get(Uri.parse('$_api/validate-token'), headers: _headers(token)).timeout(const Duration(seconds: 15));
    final j = jsonDecode(utf8.decode(res.bodyBytes));
    return j is Map && j['valid'] == true ? '${j['user_name']}' : null;
  }

  static Map<String, Object?>? _metadata(Track t) => t.artist == 'Unknown artist' || t.title.trim().isEmpty
      ? null
      : {
          'artist_name': t.rawArtist,
          'track_name': t.rawTitle,
          if (t.album != 'Unknown album') 'release_name': t.album,
          'additional_info': {
            'media_player': 'Arion',
            'submission_client': 'Arion',
            if (t.duration case final length? when length > Duration.zero) 'duration_ms': length.inMilliseconds,
          },
        };

  Future<int> _submit(String type, List<Object?> payload) async => (await _http
          .post(Uri.parse('$_api/submit-listens'),
              headers: _headers(settings.listenBrainzToken), body: jsonEncode({'listen_type': type, 'payload': payload}))
          .timeout(const Duration(seconds: 15)))
      .statusCode;

  /// Shown on your profile while the song plays; not kept there.
  Future<void> playingNow(Track t) async {
    final meta = _metadata(t);
    if (!_on || meta == null) return;
    try {
      await _submit('playing_now', [{'track_metadata': meta}]);
    } catch (e) {
      debugPrint('ListenBrainz: $e');
    }
  }

  /// A song you heard, started at [at].
  Future<void> listened(Track t, DateTime at) {
    final meta = _metadata(t);
    if (settings.listenBrainzToken.isEmpty || meta == null) return Future.value();
    settings.listenBrainzPending = [
      ...settings.listenBrainzPending,
      jsonEncode({'listened_at': at.millisecondsSinceEpoch ~/ 1000, 'track_metadata': meta}),
    ].reversed.take(_keep).toList().reversed.toList();
    return flush();
  }

  /// Sends what is waiting, one request at a time.
  Future<void> flush() => _queue = _queue.then((_) async {
        while (_on) {
          final waiting = settings.listenBrainzPending.take(_batch).toList();
          if (waiting.isEmpty) return;
          try {
            final status = await _submit('import', [for (final line in waiting) jsonDecode(line)]);
            // Refused listens would be refused again; the rest waits.
            if (status == 200) settings.listenBrainzRejected = false;
            if (status == 401) settings.listenBrainzRejected = true;
            if (status != 200 && status != 400) return;
            final sent = waiting.toSet();
            settings.listenBrainzPending = settings.listenBrainzPending.where((l) => !sent.contains(l)).toList();
          } catch (e) {
            debugPrint('ListenBrainz: $e');
            return;
          }
        }
      });
}
