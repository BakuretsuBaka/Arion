import '../core/play_counts.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/link_text.dart';
import '../core/track.dart';
import 'api_host_pool.dart';
import 'source.dart';

/// The JioSaavn catalog through the servers behind listenfree.in. It is the
/// same music as [SaavnSource], reached another way, so it keeps working when
/// the Saavn host doesn't. These are the site's own servers, not a published
/// API. Compatible public catalog servers can stand in if both are unavailable.
class ListenFreeSource extends OnlineSource {
  ListenFreeSource({
    this.quality = 160,
    List<String>? hosts,
    Future<String> Function(Uri uri)? fetch,
  }) : _hosts = List.of(hosts ?? defaultHosts),
      _fetch = fetch ?? getText;

  /// 96, 160 or 320 kbps, like Saavn.
  int quality;

  static const defaultHosts = [
    'https://backend2.listenfree.in/api',
    'https://backend.listenfree.in/api',
    ...publicHosts,
  ];

  /// Public servers with the same API. They come and go, so one that is down
  /// is kept: it may be back.
  static const publicHosts = [
    'https://saavn.bycomsolutions.com/api',
    'https://jiosaavn-api-taupe-phi.vercel.app/api',
    'https://jiosaavn-api-nine.vercel.app/api',
    'https://elitejiosaavn-api.vercel.app/api',
    'https://jsapi-teal.vercel.app/api',
    // Last: it gets JioSaavn's smaller catalog for other countries, and
    // answers with other songs for what that lacks.
    'https://saavn.sumit.co/api',
  ];

  final List<String> _hosts;
  final Future<String> Function(Uri uri) _fetch;
  final _pool = ApiHostPool();
  static const _hostTimeout = Duration(seconds: 6);
  // Not one [_hostTimeout] for each server: when this many hang, it is the
  // connection. Servers that are down answer at once, so all are reached.
  static const requestTimeout = Duration(seconds: 25);

  /// So many servers without a result settle that there is none.
  static const _enoughMisses = 4;

  @override
  Object? get configKey => quality;

  @override
  String get id => 'listenfree';
  @override
  String get name => 'ListenFree';
  @override
  String get description => 'JioSaavn via listenfree.in';
  @override
  IconData get icon => Icons.headphones_rounded;

  Future<T> _get<T>(
    String path,
    T Function(Object data) decode, {
    required bool Function(T) usable,
  }) => _pool.read(
    _hosts,
    (host) async {
      final uri = Uri.parse('$host/$path');
      final j = jsonDecode(await _fetch(uri));
      if (j is! Map || j['success'] == false || j['data'] == null) {
        throw FormatException('${uri.host}: ${(j is Map ? j['message'] : null) ?? 'no data'}');
      }
      return decode(j['data']);
    },
    usable: usable,
    timeout: _hostTimeout,
    enoughMisses: _enoughMisses,
  );

  static List<Map<String, dynamic>> _list(Object? v) =>
      [if (v is List) for (final x in v) if (x is Map) x.cast<String, dynamic>()];

  static String _unescape(Object? s) => '${s ?? ''}'
      .replaceAll('&quot;', '"')
      .replaceAll('&amp;', '&')
      .replaceAll('&#039;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');

  /// The biggest picture, made secure.
  static String? _art(Object? images) {
    final list = images is List ? images : const [];
    final url = list.isEmpty ? null : (list.last is Map ? (list.last as Map)['url'] : list.last);
    if (url is! String || url.isEmpty || url.contains('default') || url.contains('share-image')) return null;
    return url.replaceFirst(RegExp(r'\d+x\d+(?=\.\w+$)'), '500x500').replaceFirst('http://', 'https://');
  }

  static String _artists(Object? artists) {
    final primary = _list(artists is Map ? artists['primary'] : artists);
    final names = [for (final a in primary) _unescape(a['name'])];
    Track.learnArtists(names);
    return names.where((n) => n.isNotEmpty).join(', ');
  }

  /// The stream of [quality] kbps, or the nearest below it, else the lowest
  /// above.
  static String? streamOf(Object? downloads, int quality) {
    final options = <int, String>{};
    for (final d in _list(downloads)) {
      final kbps = int.tryParse('${d['quality']}'.replaceAll(RegExp(r'\D'), ''));
      final url = d['url'];
      if (kbps != null && url is String && url.startsWith('http')) options[kbps] = url.replaceFirst('http://', 'https://');
    }
    if (options.isEmpty) return null;
    final sorted = options.keys.toList()..sort();
    final fit = sorted.where((k) => k <= quality);
    return options[fit.isEmpty ? sorted.first : fit.last];
  }

  static Track? track(Map<String, dynamic> r, {int quality = 160, String? albumTitle, String? albumId, int? trackNumber, int? albumYear}) {
    final uri = streamOf(r['downloadUrl'], quality);
    if (uri == null || r['id'] == null) return null;
    final artists = _artists(r['artists']);
    final album = r['album'] is Map ? _unescape((r['album'] as Map)['name']) : _unescape(albumTitle);
    final secs = int.tryParse('${r['duration'] ?? ''}');
    PlayCounts.remember('listenfree:${r['id']}', r['playCount']);
    return Track(
      id: 'listenfree:${r['id']}',
      title: _unescape(r['name'] ?? r['title']).ifEmpty('Unknown'),
      artist: artists.isEmpty ? 'Unknown artist' : artists,
      album: (albumTitle != null ? _unescape(albumTitle) : album).ifEmpty('Unknown album'),
      origin: TrackOrigin.listenfree,
      artUrl: _art(r['image']),
      duration: secs == null || secs <= 0 ? null : Duration(seconds: secs),
      uri: uri,
      pageUrl: r['url'] as String?,
      // On an album's page, the album's year.
      year: albumYear ?? int.tryParse('${r['year'] ?? ''}'),
      trackNumber: trackNumber,
      downloadExtension: 'm4a',
      albumId: albumId ?? (r['album'] is Map ? (r['album'] as Map)['id']?.toString() : null),
      explicit: r['explicitContent'] == true,
    );
  }

  OnlineResult _song(Track t) => OnlineResult(
    title: t.title,
    subtitle: [t.artist, if (t.album != 'Unknown album') t.album].join(' • '),
    kind: ResultKind.track,
    artUrl: t.artUrl,
    duration: t.duration,
    track: t,
    pageUrl: t.pageUrl,
  );

  OnlineResult _collection(Map<String, dynamic> r, String type) {
    final artists = _artists(r['artists']);
    final count = '${r['songCount'] ?? ''}';
    return OnlineResult(
      title: _unescape(r['name'] ?? r['title']),
      subtitle: [
        if (type == 'playlist') 'Playlist' else artists,
        if ('${r['year'] ?? ''}'.isNotEmpty && r['year'] != 0) '${r['year']}',
        if (type == 'playlist' && count.isNotEmpty && count != '0' && count != 'null') '$count songs',
      ].where((x) => x.isNotEmpty).join(' • '),
      kind: ResultKind.collection,
      collectionType: type,
      artUrl: _art(r['image']),
      collectionId: '${r['id']}',
      pageUrl: r['url'] as String?,
    );
  }

  static String _searchPath(String kind, String query, int limit) =>
    'search/$kind?limit=$limit&query=${Uri.encodeQueryComponent(query)}';

  Future<List<Map<String, dynamic>>> _results(
    String kind,
    String query, {
    int limit = 30,
  }) => _get(
    _searchPath(kind, query, limit),
    (data) => _list(data is Map ? data['results'] : null),
    usable: (results) => results.isNotEmpty,
  );

  @override
  Future<List<OnlineResult>> search(String query) => _get(
    _searchPath('songs', query, 30),
    (data) => [
      for (final r in _list(data is Map ? data['results'] : null))
        if (track(r, quality: quality) case final t?) _song(t),
    ],
    usable: (results) => results.isNotEmpty,
  );

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [for (final r in await _results('albums', query)) _collection(r, 'album')];

  @override
  Future<List<OnlineResult>> searchPlaylists(String query) async => [for (final r in await _results('playlists', query)) _collection(r, 'playlist')];

  /// A language-specific substitute for Saavn's editorial Home feed.
  Future<List<DiscoverShelf>> discoverFor(String languages) async {
    final language = languages.split(',').map((value) => value.trim())
        .where((value) => value.isNotEmpty).firstOrNull ?? 'english';
    final shelves = await Future.wait([
      for (final (title, query) in const [
        ('Top Hits', 'top'),
        ('Trending Now', 'trending'),
      ])
        () async {
          try {
            final rows = await _results('playlists', '$query $language', limit: 12);
            final ids = <String>{};
            final results = [
              for (final row in rows)
                if (row['id'] != null && ids.add('${row['id']}') &&
                    '${row['name'] ?? row['title'] ?? ''}'.trim().isNotEmpty)
                  _collection(row, 'playlist'),
            ];
            return results.isEmpty ? null : DiscoverShelf(title, results, this);
          } catch (_) {
            return null;
          }
        }(),
    ]);
    return shelves.whereType<DiscoverShelf>().toList();
  }

  /// Song lookup responses may wrap the requested song in a list.
  Future<Track?> songById(String id) async {
    if (id.isEmpty) return null;
    return _get(
      'songs/${Uri.encodeComponent(id)}',
      (data) => _readSong(data, (row) => row['id']?.toString() == id),
      usable: (song) => song != null,
    );
  }

  Future<Track?> songByLink(String link) async {
    return _get(
      'songs?link=${Uri.encodeQueryComponent(link)}',
      (data) => _readSong(data, (row) => sameSaavnPage(row['url'], link)),
      usable: (song) => song != null,
    );
  }

  Track? _readSong(Object? data, bool Function(Map<String, dynamic>) matches) {
    final rows = data is Map ? [data.cast<String, dynamic>()] : _list(data);
    for (final row in rows) {
      if (!matches(row)) continue;
      if (track(row, quality: quality) case final song?) return song;
    }
    return null;
  }

  /// Share links may have different slugs for the same Saavn item.
  static bool sameSaavnPage(Object? first, String second) {
    (String, String)? key(Object? text) {
      final url = text is String ? readableLink(text) : null;
      if (url == null || !const {'www.jiosaavn.com', 'jiosaavn.com'}.contains(url.host)) return null;
      final parts = url.pathSegments.where((part) => part.isNotEmpty).toList();
      if (parts.length < 2) return null;
      final type = const {'s', 'featured'}.contains(parts.first) ? 'playlist' : parts.first;
      return (type, parts.last);
    }
    final wanted = key(second);
    return wanted != null && key(first) == wanted;
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async => [
    for (final r in await _results('artists', query))
      OnlineResult(
        title: _unescape(r['name']),
        subtitle: 'Artist',
        kind: ResultKind.artist,
        artUrl: _art(r['image']),
        collectionId: '${r['id']}',
        pageUrl: r['url'] as String?,
      ),
  ];

  Future<OnlineResult?> artistById(String id) => _get<OnlineResult?>(
    'artists/${Uri.encodeComponent(id)}?songCount=1&albumCount=1',
    (data) {
      final j = data as Map;
      final name = _unescape(j['name']);
      return name.isEmpty ? null : OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: _art(j['image']), collectionId: id);
    },
    usable: (artist) => artist != null,
  );

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    Future<List<Track>> songs(int n) => _get(
      'artists/${Uri.encodeComponent(artist.collectionId!)}/songs?page=$n',
      (data) => [for (final s in _list((data as Map)['songs'])) ?track(s, quality: quality)],
      usable: (found) => found.isNotEmpty,
    ).catchError((Object _) => <Track>[]);
    // Ten to a page: several are asked for at once.
    for (var first = 0; first < 20; first += 5) {
      final found = [for (final list in await Future.wait([for (var n = first; n < first + 5; n++) songs(n)])) ...list];
      if (found.isEmpty) return;
      yield found;
    }
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) => _get(
    'artists/${Uri.encodeComponent(artist.collectionId!)}?songCount=30&albumCount=20',
    (data) {
      final j = data as Map;
      return ArtistPageData(
        [for (final s in _list(j['topSongs'])) ?track(s, quality: quality)],
        [for (final a in [..._list(j['topAlbums']), ..._list(j['singles'])]) _collection(a, 'album')],
        image: _art(j['image']),
        subtitle: _unescape(j['dominantType'] ?? ''),
      );
    },
    usable: (page) => page.topSongs.isNotEmpty || page.collections.isNotEmpty,
  );

  @override
  Future<List<Track>> expand(OnlineResult result) => result.collectionType == 'playlist' ? playlist(result.collectionId!) : album(result.collectionId!);

  Future<List<Track>> playlist(String id, {String? link}) {
    final reference = link == null ? 'id=${Uri.encodeQueryComponent(id)}' : 'link=${Uri.encodeQueryComponent(link)}';
    return _get(
      'playlists?$reference&limit=200',
      (data) {
        final j = data as Map;
        if (link != null && j['url'] != null && !sameSaavnPage(j['url'], link)) return const <Track>[];
        return [for (final s in _list(j['songs'])) ?track(s, quality: quality)];
      },
      usable: (tracks) => tracks.isNotEmpty,
    );
  }

  Future<List<Track>> album(String id, {String? link}) {
    final reference = link == null ? 'id=${Uri.encodeQueryComponent(id)}' : 'link=${Uri.encodeQueryComponent(link)}';
    return _get(
      'albums?$reference',
      (data) {
        final j = data as Map;
        if (link != null && j['url'] != null && !sameSaavnPage(j['url'], link)) return const <Track>[];
        final songs = _list(j['songs']);
        final title = _unescape(j['name']);
        return [
          for (var i = 0; i < songs.length; i++)
            ?track(songs[i], quality: quality, albumTitle: title, albumId: j['id']?.toString() ?? id, trackNumber: i + 1, albumYear: int.tryParse('${j['year'] ?? ''}')),
        ];
      },
      usable: (tracks) => tracks.isNotEmpty,
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
