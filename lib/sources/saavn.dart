import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/des.dart';
import '../core/track.dart';
import 'source.dart';

/// JioSaavn search through the API behind saavn.odskyler.com (Rhythmax).
class SaavnSource extends OnlineSource {
  SaavnSource({this.quality = 320, String? host}) : host = host ?? defaultHost;

  /// 96, 160 or 320 kbps.
  int quality;

  /// Where the JioSaavn API (github.com/ODSkyler/jiosaavn-api) runs. JioSaavn
  /// filters its catalog by the caller's country, so the API is meant to be
  /// hosted in India (Vercel bom1); you can point Arion at your own copy.
  String host;
  static const defaultHost = 'https://rthmx.vercel.app';

  String get apiBase => '${host.replaceAll(RegExp(r'/+$'), '')}/api';
  static final _des = Des(utf8.encode('38346591'));

  @override
  String get id => 'saavn';
  @override
  String get name => 'Saavn';
  @override
  String get description => 'JioSaavn via saavn.odskyler.com';
  @override
  IconData get icon => Icons.graphic_eq_rounded;

  static String decryptMediaUrl(String encrypted) {
    final bytes = _des.decryptEcb(base64.decode(encrypted.trim()));
    return utf8.decode(bytes, allowMalformed: true).replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
  }

  static String _unescape(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&amp;', '&')
      .replaceAll('&#039;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');

  static String? _art(Object? url) =>
      (url as String?)?.replaceFirst(RegExp(r'\d+x\d+'), '500x500').replaceFirst('http://', 'https://');

  static String _artists(Object? artists) {
    final primary = ((artists as Map?)?['primary'] as List?) ?? const [];
    return primary.map((a) => _unescape('${(a as Map)['name']}')).join(', ');
  }

  Track? _song(Map<String, dynamic> r, {String? albumTitle, String? albumToken, int? trackNumber}) {
    final info = (r['more_info'] as Map?)?.cast<String, dynamic>() ?? const {};
    final enc = (r['encrypted_media_url'] ?? info['encrypted_media_url']) as String?;
    if (enc == null || enc.isEmpty) return null;
    String uri;
    try {
      uri = decryptMediaUrl(enc).replaceFirst(RegExp(r'_96(?=\.mp4)'), '_$quality');
    } catch (_) {
      return null;
    }
    var artists = _artists(info['artists'] ?? r['artists']);
    if (artists.isEmpty) artists = _unescape('${r['subtitle'] ?? ''}').split(' - ').first;
    final album = _unescape('${albumTitle ?? info['album'] ?? ''}');
    final secs = int.tryParse('${info['duration'] ?? r['duration'] ?? ''}');
    return Track(
      id: 'saavn:${r['id']}',
      title: _unescape('${r['title'] ?? 'Unknown'}'),
      artist: artists.isEmpty ? 'Unknown artist' : artists,
      album: album.isEmpty ? 'Unknown album' : album,
      origin: TrackOrigin.saavn,
      artUrl: _art(r['image']),
      duration: secs == null ? null : Duration(seconds: secs),
      uri: uri,
      pageUrl: (r['perma_url'] ?? r['track_url']) as String?,
      year: int.tryParse('${r['year'] ?? ''}'),
      trackNumber: trackNumber,
      downloadExtension: 'm4a',
      albumId: albumToken ?? (info['album_token'] ?? info['album_id'])?.toString(),
    );
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    final body = await getText(Uri.parse('$apiBase/songs?q=${Uri.encodeQueryComponent(query)}'));
    final results = ((jsonDecode(body) as Map)['results'] as List?) ?? const [];
    return [
      for (final r in results.cast<Map<String, dynamic>>())
        if (_song(r) case final t?)
          OnlineResult(
            title: t.title,
            subtitle: [t.artist, if (t.album != 'Unknown album') t.album].join(' • '),
            kind: ResultKind.track,
            artUrl: t.artUrl,
            duration: t.duration,
            track: t,
            pageUrl: t.pageUrl,
          ),
    ];
  }

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async {
    final j = await _get('albums?q=${Uri.encodeQueryComponent(query)}');
    return [for (final r in ((j['results'] as List?) ?? const []).cast<Map<String, dynamic>>()) _collection(r, 'album')];
  }

  @override
  Future<List<Track>> expand(OnlineResult result) =>
      result.collectionType == 'playlist' ? playlist(result.collectionId!) : album(result.collectionId!);

  Future<Map<String, dynamic>> _get(String path) async =>
      (jsonDecode(await getText(Uri.parse('$apiBase/$path'))) as Map).cast<String, dynamic>();

  OnlineResult _collection(Map<String, dynamic> r, String type) {
    final info = (r['more_info'] as Map?)?.cast<String, dynamic>() ?? const {};
    final artists = _artists(info['artists'] ?? r['artists']);
    final count = '${info['song_count'] ?? r['song_count'] ?? ''}';
    return OnlineResult(
      title: _unescape('${r['title'] ?? ''}'),
      subtitle: [
        if (type == 'playlist') 'Playlist' else artists.ifEmpty(_unescape('${r['subtitle'] ?? ''}')),
        if ('${r['year'] ?? ''}'.isNotEmpty) '${r['year']}',
        if (type == 'playlist' && count.isNotEmpty && count != '0') '$count songs',
      ].where((x) => x.isNotEmpty).join(' • '),
      kind: ResultKind.collection,
      collectionType: type,
      artUrl: _art(r['image']),
      collectionId: '${r['token'] ?? r['id']}',
      pageUrl: (r['perma_url'] ?? r['url'] ?? r['album_url']) as String?,
    );
  }

  @override
  Future<List<OnlineResult>> searchPlaylists(String query) async {
    final j = await _get('playlists?q=${Uri.encodeQueryComponent(query)}');
    return [for (final r in ((j['results'] as List?) ?? const []).cast<Map<String, dynamic>>()) _collection(r, 'playlist')];
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async {
    final j = await _get('artists?q=${Uri.encodeQueryComponent(query)}');
    return [
      for (final r in ((j['results'] as List?) ?? const []).cast<Map<String, dynamic>>())
        OnlineResult(
          title: _unescape('${r['name'] ?? ''}'),
          subtitle: 'Artist',
          kind: ResultKind.artist,
          artUrl: _art(r['image']),
          collectionId: '${r['token']}',
          pageUrl: r['perma_url'] as String?,
        ),
    ];
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final j = await _get('artist?token=${Uri.encodeQueryComponent(artist.collectionId!)}');
    List<Map<String, dynamic>> list(String k) => ((j[k] as List?) ?? const []).cast<Map<String, dynamic>>();
    return ArtistPageData(
      [for (final s in list('topSongs')) ?_song(s)],
      [
        for (final r in [...list('latest_release'), ...list('topAlbums'), ...list('singles')])
          _collection(r, r['type'] == 'playlist' ? 'playlist' : 'album'),
        for (final r in [...list('dedicated_artist_playlist'), ...list('featured_artist_playlist')]) _collection(r, 'playlist'),
      ],
      image: _art(j['image']),
      subtitle: _unescape('${j['subtitle'] ?? ''}'),
    );
  }

  Future<List<Track>> playlist(String token) async {
    final j = await _get('playlist?token=${Uri.encodeQueryComponent(token)}');
    final songs = ((j['list'] ?? j['songs']) as List? ?? const []).cast<Map<String, dynamic>>();
    return [for (final s in songs) ?_song(s)];
  }

  Future<List<Track>> album(String token) async {
    final j = await _get('album?token=${Uri.encodeQueryComponent(token)}');
    final songs = ((j['songs'] ?? j['list']) as List? ?? const []).cast<Map<String, dynamic>>();
    final title = _unescape('${j['title'] ?? ''}');
    return [
      for (var i = 0; i < songs.length; i++)
        ?_song(songs[i], albumTitle: title, albumToken: token, trackNumber: i + 1),
    ];
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
