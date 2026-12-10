import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/track.dart';
import 'resolver.dart';
import 'source.dart';

/// Bandcamp, streaming only: artists there sell their downloads, so Arion
/// doesn't save these songs. Search uses the site's own suggestion API; songs
/// and albums are read from their public pages.
class BandcampSource extends OnlineSource {
  /// Songs carry `bandcamp:<song page>`, resolved to a fresh link when played.
  static const scheme = 'bandcamp:';
  static const _search = 'https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic';

  @override
  String get id => 'bandcamp';
  @override
  String get name => 'Bandcamp';
  @override
  String get description => 'Independent artists on bandcamp.com (streaming only)';
  @override
  IconData get icon => Icons.album_outlined;

  Future<List<Map<String, dynamic>>> _find(String query, String filter) async {
    final res = await httpClient.bufferedRequest(
      'POST',
      Uri.parse(_search),
      headers: {'User-Agent': userAgent, 'Content-Type': 'application/json'},
      body: jsonEncode({'search_text': query, 'search_filter': filter, 'full_page': false, 'fan_id': null}),
    );
    if (res.statusCode != 200) throw Exception('bandcamp.com returned HTTP ${res.statusCode}');
    final j = await parseJsonMap(utf8.decode(res.bodyBytes));
    return ((j['auto'] as Map?)?['results'] as List? ?? const []).cast<Map<String, dynamic>>();
  }

  static String? art(Object? artId) => artId == null ? null : 'https://f4.bcbits.com/img/a${artId}_16.jpg';

  /// Only Bandcamp's own addresses; artists' custom domains aren't followed.
  static bool isPage(String url) {
    final u = Uri.tryParse(url);
    return u != null && u.scheme == 'https' && u.userInfo.isEmpty && u.host.endsWith('.bandcamp.com');
  }

  @override
  Future<List<OnlineResult>> search(String query) async => [
    for (final e in await _find(query, 't'))
      if (isPage('${e['item_url_path']}'))
        _trackResult(
          Track(
            id: 'bandcamp:${e['id']}',
            title: '${e['name']}',
            artist: '${e['band_name'] ?? 'Unknown artist'}',
            album: '${e['album_name'] ?? e['name']}',
            origin: TrackOrigin.bandcamp,
            artUrl: art(e['art_id']) ?? e['img'] as String?,
            uri: '$scheme${e['item_url_path']}',
            pageUrl: '${e['item_url_path']}',
            downloadExtension: 'mp3',
          ),
        ),
  ];

  static OnlineResult _trackResult(Track t) => OnlineResult(
    title: t.title,
    subtitle: t.artist,
    kind: ResultKind.track,
    artUrl: t.artUrl,
    track: t,
    pageUrl: t.pageUrl,
  );

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [
    for (final e in await _find(query, 'a'))
      if (isPage('${e['item_url_path']}'))
        OnlineResult(
          title: '${e['name']}',
          subtitle: '${e['band_name'] ?? ''}',
          kind: ResultKind.collection,
          artUrl: art(e['art_id']) ?? e['img'] as String?,
          collectionId: '${e['item_url_path']}',
          pageUrl: '${e['item_url_path']}',
        ),
  ];

  /// The data a track or album page carries about its songs.
  static Map<String, dynamic> pageData(String html) {
    final match = RegExp(r'data-tralbum="([^"]*)"').firstMatch(html);
    if (match == null) throw const FormatException('Bandcamp changed its pages');
    final json = match[1]!.replaceAll('&quot;', '"').replaceAll('&#39;', "'").replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&');
    return jsonDecode(json) as Map<String, dynamic>;
  }

  static List<Track> tracksOf(Map<String, dynamic> data, String page) {
    final current = (data['current'] as Map?) ?? const {};
    final isAlbum = data['item_type'] == 'album';
    final year = RegExp(r'\b(19|20)\d\d\b').firstMatch('${data['album_release_date'] ?? current['release_date']}')?[0];
    return [
      for (final s in (data['trackinfo'] as List? ?? const []).cast<Map<String, dynamic>>())
        // Songs without a stream can only be bought.
        if (s['file'] is Map && s['title_link'] is String)
          Track(
            id: 'bandcamp:${s['track_id'] ?? s['id']}',
            title: '${s['title']}',
            artist: '${s['artist'] ?? data['artist'] ?? 'Unknown artist'}',
            album: '${isAlbum ? current['title'] : s['title']}',
            origin: TrackOrigin.bandcamp,
            artUrl: art(data['art_id']),
            duration: switch (s['duration']) {
              final num seconds when seconds > 0 => Duration(milliseconds: (seconds * 1000).round()),
              _ => null,
            },
            uri: '$scheme${Uri.parse(page).resolve('${s['title_link']}')}',
            pageUrl: '${Uri.parse(page).resolve('${s['title_link']}')}',
            year: year == null ? null : int.parse(year),
            trackNumber: isAlbum && s['track_num'] is int ? s['track_num'] as int : null,
            albumId: isAlbum ? page : null,
            downloadExtension: 'mp3',
          ),
    ];
  }

  Future<List<Track>> album(String page) async {
    if (!isPage(page)) return const [];
    return tracksOf(pageData(await getText(Uri.parse(page))), page);
  }

  @override
  Future<List<Track>> expand(OnlineResult result) => album(result.collectionId ?? '');

  Future<ResolvedStream> stream(Track t) async {
    final page = t.uri!.substring(scheme.length);
    if (!isPage(page)) throw const FormatException('Not a Bandcamp page');
    final songs = (pageData(await getText(Uri.parse(page)))['trackinfo'] as List? ?? const []).cast<Map<String, dynamic>>();
    final link = songs.map((s) => (s['file'] as Map?)?['mp3-128']).whereType<String>().firstOrNull;
    if (link == null) throw Exception('This song can’t be streamed from Bandcamp');
    return ResolvedStream(link);
  }
}
