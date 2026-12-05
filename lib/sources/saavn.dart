import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/des.dart';
import '../core/track.dart';
import 'source.dart';

/// JioSaavn search through the API behind saavn.odskyler.com (Rhythmax).
class SaavnSource extends OnlineSource {
  SaavnSource({this.quality = 320});

  /// 96, 160 or 320 kbps.
  int quality;

  static const apiBase = 'https://rthmx.vercel.app/api';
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
    final body = await getText(Uri.parse('$apiBase/albums?q=${Uri.encodeQueryComponent(query)}'));
    final results = ((jsonDecode(body) as Map)['results'] as List?) ?? const [];
    return [
      for (final r in results.cast<Map<String, dynamic>>())
        OnlineResult(
          title: _unescape('${r['title'] ?? ''}'),
          subtitle: [
            _artists((r['more_info'] as Map?)?['artists']).ifEmpty(_unescape('${r['subtitle'] ?? ''}')),
            if ('${r['year'] ?? ''}'.isNotEmpty) '${r['year']}',
          ].join(' • '),
          kind: ResultKind.collection,
          artUrl: _art(r['image']),
          collectionId: '${r['token']}',
          pageUrl: r['perma_url'] as String?,
        ),
    ];
  }

  @override
  Future<List<Track>> expand(OnlineResult result) => album(result.collectionId!);

  Future<List<Track>> album(String token) async {
    final body = await getText(Uri.parse('$apiBase/album?token=${Uri.encodeQueryComponent(token)}'));
    final j = (jsonDecode(body) as Map).cast<String, dynamic>();
    final songs = ((j['songs'] as List?) ?? const []).cast<Map<String, dynamic>>();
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
