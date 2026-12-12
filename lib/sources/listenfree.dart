import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/track.dart';
import 'source.dart';

/// The JioSaavn catalog through the servers behind listenfree.in. It is the
/// same music as [SaavnSource], reached another way, so it keeps working when
/// the Saavn host doesn't. These are the site's own servers, not a published
/// API: they are tried one after the other, and may change without notice.
class ListenFreeSource extends OnlineSource {
  ListenFreeSource({this.quality = 160, List<String>? hosts, Future<String> Function(Uri uri)? fetch})
    : _hosts = [...(hosts ?? defaultHosts)],
      _fetch = fetch ?? getText;

  /// 96, 160 or 320 kbps, like Saavn.
  int quality;

  static const defaultHosts = ['https://backend2.listenfree.in/api', 'https://backend.listenfree.in/api'];

  final List<String> _hosts;
  final Future<String> Function(Uri uri) _fetch;

  @override
  String get id => 'listenfree';
  @override
  String get name => 'ListenFree';
  @override
  String get description => 'JioSaavn via listenfree.in';
  @override
  IconData get icon => Icons.headphones_rounded;

  /// The answer's `data`, from the first server that gives one. The one that
  /// worked is asked first next time.
  Future<Object?> _get(String path) async {
    Object? failure;
    for (final host in [..._hosts]) {
      try {
        final body = await _fetch(Uri.parse('$host/$path')).timeout(const Duration(seconds: 10));
        final j = jsonDecode(body);
        if (j is Map && j['success'] != false && j['data'] != null) {
          if (_hosts.first != host) {
            _hosts
              ..remove(host)
              ..insert(0, host);
          }
          return j['data'];
        }
        failure = Exception('${Uri.parse(host).host}: ${(j is Map ? j['message'] : null) ?? 'no data'}');
      } catch (e) {
        failure = e;
      }
    }
    throw failure ?? Exception('No ListenFree server answered');
  }

  static List<Map<String, dynamic>> _list(Object? v) => [for (final x in (v as List?) ?? const []) if (x is Map) x.cast<String, dynamic>()];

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
    if (url is! String || url.isEmpty || url.contains('default')) return null;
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

  Future<List<Map<String, dynamic>>> _results(String kind, String query, [int limit = 30]) async {
    final data = await _get('search/$kind?limit=$limit&query=${Uri.encodeQueryComponent(query)}');
    return _list(data is Map ? data['results'] : null);
  }

  @override
  Future<List<OnlineResult>> search(String query) async => [
    for (final r in await _results('songs', query))
      if (track(r, quality: quality) case final t?) _song(t),
  ];

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [for (final r in await _results('albums', query)) _collection(r, 'album')];

  @override
  Future<List<OnlineResult>> searchPlaylists(String query) async => [for (final r in await _results('playlists', query)) _collection(r, 'playlist')];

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

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final j = ((await _get('artists/${Uri.encodeComponent(artist.collectionId!)}?songCount=30&albumCount=20')) as Map).cast<String, dynamic>();
    return ArtistPageData(
      [for (final s in _list(j['topSongs'])) ?track(s, quality: quality)],
      [for (final a in [..._list(j['topAlbums']), ..._list(j['singles'])]) _collection(a, 'album')],
      image: _art(j['image']),
      subtitle: _unescape(j['dominantType'] ?? ''),
    );
  }

  @override
  Future<List<Track>> expand(OnlineResult result) => result.collectionType == 'playlist' ? playlist(result.collectionId!) : album(result.collectionId!);

  Future<List<Track>> playlist(String id) async {
    final j = ((await _get('playlists?id=${Uri.encodeQueryComponent(id)}&limit=200')) as Map).cast<String, dynamic>();
    return [for (final s in _list(j['songs'])) ?track(s, quality: quality)];
  }

  Future<List<Track>> album(String id) async {
    final j = ((await _get('albums?id=${Uri.encodeQueryComponent(id)}')) as Map).cast<String, dynamic>();
    final songs = _list(j['songs']);
    final title = _unescape(j['name']);
    return [
      for (var i = 0; i < songs.length; i++)
        ?track(songs[i], quality: quality, albumTitle: title, albumId: id, trackNumber: i + 1, albumYear: int.tryParse('${j['year'] ?? ''}')),
    ];
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
