import 'package:flutter/foundation.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/track.dart';

/// A country Radio Browser has stations for.
class RadioCountry {
  const RadioCountry(this.code, this.name, this.stations);
  final String code;
  final String name;
  final int stations;
}

/// Live radio from [Radio Browser](https://www.radio-browser.info): a free,
/// community-run directory of ~50,000 stations. No account or key; the
/// stations are plain stream links the player opens directly.
///
/// Stations are [Track]s with [TrackOrigin.radio] so the player, queue and
/// mini player work with them as they are.
class RadioBrowser {
  RadioBrowser({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const _agent = 'Arion (https://github.com/BakuretsuBaka/Arion)';

  /// Mirrors to try when the server list can't be fetched.
  static const _fallback = ['de1.api.radio-browser.info', 'de2.api.radio-browser.info', 'fi1.api.radio-browser.info'];
  List<String>? _servers;
  int _next = 0;

  /// Genre chips (Radio Browser tags).
  static const genres = <(String, String)>[
    ('Pop', 'pop'),
    ('Rock', 'rock'),
    ('Hip-Hop', 'hip hop'),
    ('Electronic', 'electronic'),
    ('Dance', 'dance'),
    ('Chill', 'chillout'),
    ('Jazz', 'jazz'),
    ('Classical', 'classical'),
    ('Metal', 'metal'),
    ('80s', '80s'),
    ('Oldies', 'oldies'),
    ('News', 'news'),
    ('Talk', 'talk'),
  ];

  Future<List<String>> _serverList() async {
    if (_servers != null) return _servers!;
    try {
      final r = await _client
          .get(Uri.https('all.api.radio-browser.info', '/json/servers'), headers: {'User-Agent': _agent})
          .timeout(const Duration(seconds: 8));
      final names = {
        for (final s in jsonDecode(r.body) as List) '${(s as Map)['name']}',
      }.toList()
        ..shuffle();
      if (names.isNotEmpty) return _servers = names;
    } catch (e) {
      debugPrint('Could not list Radio Browser servers: $e');
    }
    return _servers = [..._fallback];
  }

  /// GET on one server, trying the next one when a server is down.
  Future<dynamic> _get(String path, [Map<String, String>? query]) async {
    final servers = await _serverList();
    Object? last;
    for (var i = 0; i < servers.length; i++) {
      final host = servers[(_next + i) % servers.length];
      try {
        final r = await _client
            .get(Uri.https(host, path, query), headers: {'User-Agent': _agent})
            .timeout(const Duration(seconds: 12));
        if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
        _next = (_next + i) % servers.length;
        return jsonDecode(utf8.decode(r.bodyBytes));
      } catch (e) {
        last = e;
      }
    }
    throw Exception('Radio Browser is unreachable ($last)');
  }

  Future<List<Track>> _stations(Map<String, String> query) async {
    final list = await _get('/json/stations/search', {
      'hidebroken': 'true',
      'order': 'clickcount',
      'reverse': 'true',
      'limit': '60',
      ...query,
    }) as List;
    final seen = <String>{};
    return [
      for (final s in list)
        if (stationFromJson((s as Map).cast()) case final t? when seen.add(t.uri!)) t,
    ];
  }

  /// Most listened stations in a country (ISO code, e.g. "DE").
  Future<List<Track>> popular(String countryCode) => _stations({'countrycode': countryCode});

  /// Stations of a genre, from [countryCode] first; worldwide when the
  /// country has only a few.
  Future<List<Track>> genre(String tag, {String? countryCode}) async {
    if (countryCode != null) {
      final local = await _stations({'tag': tag, 'countrycode': countryCode});
      if (local.length >= 12) return local;
      final world = await _stations({'tag': tag});
      final ids = {for (final t in local) t.id};
      return [...local, ...world.where((t) => !ids.contains(t.id))];
    }
    return _stations({'tag': tag});
  }

  /// Stations whose name matches.
  Future<List<Track>> search(String name) => _stations({'name': name.trim(), 'limit': '50'});

  /// Countries with stations, most first.
  Future<List<RadioCountry>> countries() async {
    final list = await _get('/json/countries', {'order': 'stationcount', 'reverse': 'true', 'hidebroken': 'true'}) as List;
    return [
      for (final c in list)
        if ((c as Map)['iso_3166_1'] case final String code when code.length == 2 && (c['stationcount'] as int? ?? 0) > 0)
          RadioCountry(code.toUpperCase(), '${c['name']}', c['stationcount'] as int),
    ];
  }

  /// Tells Radio Browser a station was played (their popularity ranking
  /// counts on it). Fire and forget.
  void countClick(Track station) {
    final uuid = uuidOf(station);
    if (uuid == null) return;
    _get('/json/url/$uuid').ignore();
  }

  static const _prefix = 'radio:';

  static String? uuidOf(Track t) => t.id.startsWith(_prefix) ? t.id.substring(_prefix.length) : null;

  /// Try the other listed stream before looking up fresh addresses.
  Stream<Track> alternatives(Track station) async* {
    final seen = {station.uri};
    for (final url in station.alternateUris) {
      if (_streamUrl(url) != null && seen.add(url)) yield station.copyWith(uri: url);
    }
    final uuid = uuidOf(station);
    if (uuid == null || uuid.isEmpty) return;
    try {
      final rows = await _get('/json/stations/byuuid', {'uuids': uuid}) as List;
      for (final row in rows.whereType<Map>()) {
        final updated = stationFromJson(row.cast());
        if (updated == null || updated.id != station.id) continue;
        for (final url in [updated.uri!, ...updated.alternateUris]) {
          if (seen.add(url)) yield station.copyWith(uri: url);
        }
        return;
      }
    } catch (_) {
      // The saved station is still available to retry later.
    }
  }

  static String? _streamUrl(Object? value) {
    if (value is! String) return null;
    final url = value.trim();
    final uri = Uri.tryParse(url);
    return uri != null && uri.host.isNotEmpty &&
        (uri.scheme == 'http' || uri.scheme == 'https') ? url : null;
  }

  /// A station from Radio Browser's JSON, or null if it has no stream.
  static Track? stationFromJson(Map<String, dynamic> s) {
    final uuid = s['stationuuid'] as String?;
    final urls = {for (final raw in [s['url_resolved'], s['url']]) ?_streamUrl(raw)};
    final name = (s['name'] as String? ?? '').trim();
    if (uuid == null || urls.isEmpty || name.isEmpty) return null;
    final favicon = (s['favicon'] as String? ?? '').trim();
    final homepage = (s['homepage'] as String? ?? '').trim();
    return Track(
      id: '$_prefix$uuid',
      title: name,
      origin: TrackOrigin.radio,
      artist: describe(s),
      uri: urls.first,
      alternateUris: List.unmodifiable(urls.skip(1)),
      artUrl: favicon.startsWith('http') ? favicon : null,
      pageUrl: homepage.startsWith('http') ? homepage : null,
    );
  }

  /// "Germany • Pop, Rock": the country and the first few genres.
  static String describe(Map<String, dynamic> s) {
    final country = (s['country'] as String? ?? '').trim();
    final tags = (s['tags'] as String? ?? '')
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty && t.length < 20)
        .take(3)
        .map((t) => t[0].toUpperCase() + t.substring(1))
        .toList();
    final parts = [if (country.isNotEmpty) country, if (tags.isNotEmpty) tags.join(', ')];
    return parts.isEmpty ? 'Radio' : parts.join(_between);
  }

  static const _between = ' • ';

  /// What [describe] put together, apart again: the genres, and the country
  /// under them. A station with only one of the two has just that.
  static (String, String?) linesOf(Track station) {
    final at = station.artist.indexOf(_between);
    if (at < 0) return (station.artist, null);
    return (station.artist.substring(at + _between.length), station.artist.substring(0, at));
  }
}
