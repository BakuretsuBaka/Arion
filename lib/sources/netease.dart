import 'dart:convert';

import '../core/request_cancellation.dart';

import 'package:flutter/material.dart';

import '../core/track.dart';
import 'api_host_pool.dart';
import 'resolver.dart';
import 'source.dart';

/// Searches the NetEase and Kugou catalogs and resolves audio URLs
/// through the public API mirrors and Meting endpoints.
class NetEaseSource extends OnlineSource {
  NetEaseSource({
    Iterable<String> mirrors = publicMirrors,
    Future<String> Function(Uri)? fetch,
    bool Function()? enabled,
    bool Function()? preferFlac,
    Iterable<String> metingPlatforms = const ['kugou'],
  }) : _mirrors = mirrors.toList(growable: false),
       _fetch = fetch,
       _enabled = enabled ?? (() => true),
       _preferFlac = preferFlac ?? (() => false),
       _platforms = metingPlatforms.toSet();

  static const sourceId = 'netease';
  static const scheme = 'netease:';
  static const publicMirrors = [
    'https://ncm.squid.wtf/api',
    'https://zm.wwoyun.cn',
    'https://ncm.zhenxin.me',
    'https://zm.i9mr.com',
    'https://music.mcseekeri.com',
  ];
  static const meting = 'https://meting-woker.elaina.cat/api';
  static const injahow = 'https://api.injahow.cn/meting/';
  static const _timeout = Duration(seconds: 6);
  final List<String> _mirrors;
  final Future<String> Function(Uri)? _fetch;
  final bool Function() _enabled;
  final bool Function() _preferFlac;
  final Set<String> _platforms;
  final _pool = ApiHostPool();

  @override
  String get id => sourceId;
  @override
  String get name => 'NetEase/Kugou';
  @override
  String get description => 'NetEase and Kugou music catalogs';
  @override
  IconData get icon => Icons.library_music_outlined;

  static bool numericId(String id) => RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(id);
  static bool lookupId(String id) => numericId(id) ||
      RegExp(r'^kugou:[a-f0-9]{32}$').hasMatch(id);
  static bool trackId(String id) => id.startsWith(scheme) && lookupId(id.substring(scheme.length));
  static String page(String kind, String id) => 'https://music.163.com/$kind?id=$id';

  static Map<String, dynamic> _map(Object? o) => o is Map<String, dynamic> ? o : const {};
  static List<Map<String, dynamic>> _rows(Object? o) =>
      o is List ? o.whereType<Map<String, dynamic>>().toList() : const [];
  static String? _text(Object? o) => o is String && o.trim().isNotEmpty ? o.trim() : null;
  static String _id(Object? o) => o is int ? '$o' : _text(o) ?? '';
  static String? _art(Object? o) {
    final s = _text(o);
    if (s == null) return null;
    final u = Uri.tryParse(s);
    if (u == null || u.userInfo.isNotEmpty || u.host.isEmpty ||
        (u.scheme != 'http' && u.scheme != 'https')) {
      return null;
    }
    final host = u.host.toLowerCase();
    final known = const ['music.126.net', 'music.163.com', 'kugou.com', 'kgimg.com']
        .any((d) => host == d || host.endsWith('.$d'));
    final imageProxy = host == 'meting-woker.elaina.cat' && u.path == '/api' &&
        u.queryParameters['type'] == 'pic';
    if (!known && !imageProxy) return null;
    return u.replace(scheme: 'https').toString();
  }

  static int? _positive(Object? o) => o is int && o > 0 ? o : null;
  static int? _year(Object? o) {
    if (o is! int || o <= 0 || o > 4102444800000) return null;
    return DateTime.fromMillisecondsSinceEpoch(o, isUtc: true).year;
  }

  static String? _artists(Object? rows) {
    final names = _rows(rows).map((a) => _text(a['name'])).nonNulls.toList();
    Track.learnArtists(names);
    return names.isEmpty ? null : names.join(', ');
  }

  static Track? nativeTrack(Map<String, dynamic> row, {Map<String, dynamic>? album}) {
    final id = _id(row['id']), title = _text(row['name']);
    if (!numericId(id) || title == null) return null;
    final a = _map(row['al'] ?? row['album']);
    final al = {...?album, ...a};
    final alId = _id(al['id']);
    final duration = row['dt'] ?? row['duration'];
    return Track(
      id: '$scheme$id', origin: TrackOrigin.netease, title: title,
      artist: _artists(row['ar'] ?? row['artists']) ?? 'Unknown artist',
      album: _text(al['name']) ?? 'Unknown album',
      albumId: numericId(alId) ? alId : null,
      albumUrl: numericId(alId) ? page('album', alId) : null,
      artUrl: _art(al['picUrl'] ?? al['blurPicUrl']),
      duration: duration is int && duration > 0 ? Duration(milliseconds: duration) : null,
      year: _year(row['publishTime'] ?? al['publishTime']),
      trackNumber: _positive(row['no']),
      discNumber: int.tryParse('${row['cd'] ?? ''}'),
      // One of the flags in this number.
      explicit: switch (row['mark']) { final int flags => flags & 0x100000 != 0, _ => false },
      uri: '$scheme$id',
      pageUrl: page('song', id),
    );
  }

  static Track? metingTrack(Map<String, dynamic> row, String platform, {String? knownId}) {
    final id = knownId ?? _id(row['id']), title = _text(row['name'] ?? row['title']);
    if (title == null || (row['source'] != null && _text(row['source'])?.toLowerCase() != platform)) return null;
    final value = platform == 'netease' ? id : '$platform:${id.toLowerCase()}';
    if (!lookupId(value)) return null;
    final names = row['artist'];
    final artists = names is List ? names.map(_text).nonNulls.toList() : [_text(names)].nonNulls.toList();
    Track.learnArtists(artists);
    return Track(
      id: '$scheme$value', origin: TrackOrigin.netease, title: title,
      artist: artists.isEmpty ? 'Unknown artist' : artists.join(', '),
      album: _text(row['album']) ?? 'Unknown album',
      uri: '$scheme$value',
      pageUrl: platform == 'netease' ? page('song', id) : null,
      artUrl: _art(row['cover'] ?? row['pic']),
    );
  }

  static OnlineResult _song(Track t) => OnlineResult(
    title: t.title, subtitle: t.artist, kind: ResultKind.track,
    track: t, artUrl: t.artUrl, duration: t.duration, pageUrl: t.pageUrl,
  );

  static OnlineResult? _result(Map<String, dynamic> row, String type) {
    final id = _id(row['id']), name = _text(row['name']);
    if (!numericId(id) || name == null) return null;
    return OnlineResult(
      title: name,
      subtitle: type == 'artist' ? '' : type == 'playlist'
          ? _text(_map(row['creator'])['nickname']) ?? ''
          : _artists(row['artists']) ?? _text(_map(row['artist'])['name']) ?? '',
      kind: type == 'artist' ? ResultKind.artist : ResultKind.collection,
      collectionType: type, collectionId: id, catalogId: id,
      artUrl: _art(row['picUrl'] ?? row['img1v1Url'] ?? row['coverImgUrl']),
      pageUrl: page(type, id),
    );
  }

  Future<Object?> _read(Uri uri) async {
    if (!_enabled() || httpClient.offline || RequestCancellation.current?.isCancelled == true) {
      throw StateError('NetEase/Kugou is unavailable');
    }
    final fetch = _fetch;
    if (fetch != null) return jsonDecode(await fetch(uri));
    final response = await httpClient.bufferedRequest(
      'GET', uri, headers: {'User-Agent': userAgent, 'Accept': 'application/json'},
      timeout: _timeout,
    );
    if (response.statusCode != 200) {
      // A forbidden mirror is not useful for any query this minute.
      throw SourceHttpException(uri, response.statusCode,
        deploymentError: response.statusCode == 403 ? 'DEPLOYMENT_FORBIDDEN' : null);
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<Map<String, dynamic>> _native(
    String route, Map<String, String> params, bool Function(Map<String, dynamic>) usable,
  ) => _pool.read(_mirrors, (host) async {
    final base = Uri.parse(host);
    final uri = base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$route',
      queryParameters: params,
    );
    final j = _map(await _read(uri));
    if (j['code'] != 200) throw FormatException('Invalid catalog response from ${uri.host}');
    return j;
  }, usable: usable, timeout: _timeout, enoughMisses: 2);

  Future<List<Track>> _meting(String query, String platform) async {
    final base = Uri.parse(meting);
    final j = await _read(base.replace(queryParameters: {
      'server': platform, 'type': 'search', 'id': query, 'limit': '24',
    }));
    return _rows(j).map((r) => metingTrack(r, platform)).nonNulls.toList();
  }

  Future<List<Map<String, dynamic>>> _nativeSearch(String query, String type, int code) async {
    if (query.trim().isEmpty) return const [];
    final j = await _native('search', {'keywords': query, 'type': '$code', 'limit': '24'},
      (j) => _rows(_map(j['result'])[type]).isNotEmpty);
    return _rows(_map(j['result'])[type]);
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    if (query.trim().isEmpty) return const [];
    Future<List<Track>> native() async {
      try {
        final rows = await _nativeSearch(query, 'songs', 1);
        final light = rows.map(nativeTrack).nonNulls.toList();
        if (light.isNotEmpty) {
          // Enrich in one request. A failing detail endpoint must not hide search.
          try {
            final rich = await _details(light.map((t) => t.id.substring(scheme.length)));
            return [for (final t in light) rich[t.id] ?? t];
          } catch (_) {
            return light;
          }
        }
      } catch (_) {
        // Meting can still have the same catalog.
      }
      return _meting(query, 'netease');
    }
    Object? error;
    var successes = 0;
    Future<List<Track>> attempt(Future<List<Track>> work) async {
      try {
        final tracks = await work;
        successes++;
        return tracks;
      } catch (e) {
        error ??= e;
        return const [];
      }
    }
    final results = await Future.wait([
      attempt(native()),
      for (final p in _platforms)
        if (p == 'kugou') attempt(_meting(query, p)),
    ]);
    if (successes == 0 && error != null) throw error!;
    final seen = <String>{};
    final songs = <OnlineResult>[];
    // Interleave the catalogs; the same NetEase ID from another mirror is one song.
    for (var i = 0; results.any((r) => i < r.length); i++) {
      for (final list in results) {
        if (i < list.length && seen.add(list[i].id)) songs.add(_song(list[i]));
      }
    }
    return songs;
  }

  /// The songs that can be there as FLAC, in one request: without the covers
  /// and without Kugou, whose songs never are. Somebody waits for this one.
  Future<List<OnlineResult>> searchFlac(String query) async =>
      [for (final row in await _nativeSearch(query, 'songs', 1)) ?nativeTrack(row)].map(_song).toList();

  /// With [all], another mirror is asked for what one leaves out.
  Future<Map<String, Track>> _details(Iterable<String> ids, {bool all = false}) async {
    final valid = ids.where(numericId).toSet().toList();
    final tracks = <String, Track>{};
    for (var i = 0; i < valid.length; i += 100) {
      final wanted = valid.skip(i).take(100).toList();
      await _native('song/detail', {'ids': wanted.join(',')}, (j) {
        final songs = _rows(j['songs']);
        for (final t in songs.map(nativeTrack).nonNulls) {
          tracks[t.id] ??= t;
        }
        return all ? wanted.every((id) => tracks.containsKey('$scheme$id')) : songs.isNotEmpty;
      });
    }
    return tracks;
  }

  Future<Track?> song(String id) async {
    if (!numericId(id)) return null;
    try {
      final found = (await _details([id]))['$scheme$id'];
      if (found != null) return found;
    } catch (_) {}
    // This older Meting API can look up a known song but cannot search.
    try {
      final j = await _read(Uri.parse(injahow).replace(queryParameters: {
        'server': 'netease', 'type': 'song', 'id': id,
      }));
      final rows = _rows(j);
      return rows.length == 1 ? metingTrack(rows.single, 'netease', knownId: id) : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<OnlineResult>> _collections(String q, String key, int code, String kind) async =>
      (await _nativeSearch(q, key, code)).map((r) => _result(r, kind)).nonNulls.toList();

  @override
  Future<List<OnlineResult>> searchAlbums(String query) => _collections(query, 'albums', 10, 'album');
  @override
  Future<List<OnlineResult>> searchArtists(String query) => _collections(query, 'artists', 100, 'artist');
  @override
  Future<List<OnlineResult>> searchPlaylists(String query) => _collections(query, 'playlists', 1000, 'playlist');

  Future<List<Track>> album(String id) async {
    if (!numericId(id)) return const [];
    final j = await _native('album', {'id': id}, (j) => _rows(j['songs']).isNotEmpty);
    return _rows(j['songs']).map((r) => nativeTrack(r, album: _map(j['album']))).nonNulls.toList();
  }

  Future<(String?, List<Track>)> playlistPage(String id) async {
    if (!numericId(id)) return (null, const <Track>[]);
    final j = await _native('playlist/detail', {'id': id}, (j) {
      final p = _map(j['playlist']);
      final listed = _rows(p['trackIds']).length;
      return p.isNotEmpty && (listed > 0 ? listed : _rows(p['tracks']).length) >= (_positive(p['trackCount']) ?? 0);
    });
    final p = _map(j['playlist']);
    final name = _text(p['name']);
    final initial = _rows(p['tracks']).map(nativeTrack).nonNulls.toList();
    final ids = _rows(p['trackIds']).map((r) => _id(r['id'])).where(numericId).toList();
    if (ids.isEmpty) {
      if ((_positive(p['trackCount']) ?? 0) > initial.length) throw StateError('Incomplete playlist response');
      return (name, initial);
    }
    final tracks = {for (final t in initial) t.id: t};
    final missing = [for (final id in ids) if (!tracks.containsKey('$scheme$id')) id];
    if (missing.isNotEmpty) tracks.addAll(await _details(missing, all: true));
    final complete = [for (final id in ids) if (tracks.containsKey('$scheme$id')) tracks['$scheme$id']!];
    // Never silently present a truncated playlist as the complete one.
    if (complete.length != ids.length || (_positive(p['trackCount']) ?? 0) > ids.length) {
      throw StateError('Incomplete playlist response');
    }
    return (name, complete);
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async => result.collectionType == 'playlist'
      ? (await playlistPage(result.collectionId ?? '')).$2
      : await album(result.collectionId ?? '');

  Future<OnlineResult?> artistById(String id) async {
    if (!numericId(id)) return null;
    final j = await _native('artists', {'id': id}, (j) => _map(j['artist']).isNotEmpty);
    return _result(_map(j['artist']), 'artist');
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final id = artist.collectionId ?? '';
    if (!numericId(id)) return ArtistPageData(const [], const []);
    final j = await _native('artists', {'id': id}, (j) => _map(j['artist']).isNotEmpty);
    final person = _map(j['artist']);
    final collections = <OnlineResult>[];
    final seen = <String>{};
    for (var offset = 0; offset < 1000; offset += 50) {
      final Map<String, dynamic> list;
      try {
        list = await _native('artist/album', {'id': id, 'limit': '50', 'offset': '$offset'},
          (j) => _rows(j['hotAlbums']).isNotEmpty);
      } catch (_) {
        // The page shows what there is.
        if (collections.isEmpty && _rows(j['hotSongs']).isEmpty) rethrow;
        break;
      }
      final rows = _rows(list['hotAlbums']);
      for (final r in rows.map((r) => _result(r, 'album')).nonNulls) {
        if (seen.add(r.collectionId!)) collections.add(r);
      }
      if (rows.length < 50 || list['more'] != true) break;
    }
    return ArtistPageData(
      _rows(j['hotSongs']).map(nativeTrack).nonNulls.toList(), collections,
      image: _art(person['picUrl'] ?? person['img1v1Url']),
      about: _text(person['briefDesc']),
    );
  }

  @override
  Future<OnlineResult?> artistOf(Track t, String name) async {
    if (!trackId(t.id)) return null;
    final id = t.id.substring(scheme.length);
    if (!numericId(id)) return null;
    final j = await _native('song/detail', {'ids': id}, (j) => _rows(j['songs']).isNotEmpty);
    final song = _rows(j['songs']).firstOrNull;
    final people = _rows(song?['ar'] ?? song?['artists']);
    final matching = people.where((r) => _text(r['name'])?.toLowerCase() == name.trim().toLowerCase()).firstOrNull;
    return matching == null ? null : _result(matching, 'artist');
  }

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    final id = artist.collectionId ?? '';
    if (!numericId(id)) return;
    final seen = {for (final t in page.topSongs) t.id};
    for (var offset = 0; offset < 1000; offset += 100) {
      final j = await _native('artist/songs', {'id': id, 'limit': '100', 'offset': '$offset'},
        (j) => _rows(j['songs']).isNotEmpty);
      final rows = _rows(j['songs']);
      yield [for (final t in rows.map(nativeTrack).nonNulls) if (seen.add(t.id)) t];
      if (rows.length < 100 || j['more'] != true) return;
    }
  }

  static const _audioDomains = ['music.126.net', 'music.163.com', 'kugou.com', 'trackcontent.kugou.com'];

  static Uri? _audioUri(Object? value) {
    final s = _text(value);
    if (s == null) return null;
    final u = Uri.tryParse(s);
    if (u == null || u.userInfo.isNotEmpty || u.host.isEmpty ||
        (u.scheme != 'http' && u.scheme != 'https')) {
      return null;
    }
    final host = u.host.toLowerCase();
    if (!_audioDomains.any((d) => host == d || host.endsWith('.$d'))) return null;
    return u.replace(scheme: 'https');
  }

  /// Whether [row] has the audio of the whole song: a mirror without a paid
  /// account gives 45 seconds of many.
  static bool _wholeSong(Map<String, dynamic> row) => row['freeTrialInfo'] == null && _audioUri(row['url']) != null;

  Future<ResolvedStream> stream(Track track) async {
    final uri = track.uri ?? '';
    if (!uri.startsWith(scheme)) throw const FormatException('Not a NetEase track');
    final value = uri.substring(scheme.length);
    if (!lookupId(value)) throw const FormatException('Invalid NetEase track id');

    if (numericId(value)) {
      // Native mirrors: /song/url returns a playable audio URL for a numeric id,
      // the best there is up to the rate asked for: above 320 kbps that is FLAC,
      // or the MP3 of a song without one.
      try {
        final j = await _native('song/url', {'id': value, 'br': _preferFlac() ? '999000' : '320000'},
          (j) => _rows(j['data']).any(_wholeSong));
        final row = _rows(j['data']).firstWhere(_wholeSong);
        final type = _text(row['type'])?.toLowerCase();
        return ResolvedStream.withExtension(
          _audioUri(row['url'])!.toString(),
          const ['mp3', 'flac', 'm4a'].contains(type) ? type : null,
          lossless: type == 'flac',
        );
      } catch (_) {
        // Mirrors may be down; try Meting.
      }
    }

    // Meting: works for both NetEase numeric ids and Kugou hashes.
    final platform = value.startsWith('kugou:') ? 'kugou' : 'netease';
    final metingId = value.startsWith('kugou:') ? value.substring('kugou:'.length) : value;
    for (final base in [meting, injahow]) {
      try {
        final j = await _read(Uri.parse(base).replace(queryParameters: {
          'server': platform, 'type': 'url', 'id': metingId,
        }));
        final url = _text(j is Map ? j['url'] : j is List && j.isNotEmpty ? j[0]['url'] : null);
        if (url != null) {
          final u = Uri.tryParse(url);
          if (u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty) {
            return ResolvedStream(u.replace(scheme: 'https').toString());
          }
        }
      } catch (_) {
        // Try the next Meting endpoint.
      }
    }
    throw StateError('No audio URL available for this track');
  }
}
