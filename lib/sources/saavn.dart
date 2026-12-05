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
  String get description => 'JioSaavn via saavn.odskyler.com — stream & download';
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

  @override
  Future<List<OnlineResult>> search(String query) async {
    final body = await getText(Uri.parse('$apiBase/songs?q=${Uri.encodeQueryComponent(query)}'));
    final json = jsonDecode(body) as Map<String, dynamic>;
    final results = (json['results'] as List?) ?? const [];
    final out = <OnlineResult>[];
    for (final r in results.cast<Map<String, dynamic>>()) {
      final info = (r['more_info'] as Map?)?.cast<String, dynamic>() ?? const {};
      final enc = (r['encrypted_media_url'] ?? info['encrypted_media_url']) as String?;
      if (enc == null || enc.isEmpty) continue;
      String? uri;
      try {
        uri = decryptMediaUrl(enc).replaceFirst(RegExp(r'_96(?=\.mp4)'), '_$quality');
      } catch (_) {
        continue;
      }
      final primary = ((info['artists'] as Map?)?['primary'] as List?) ?? const [];
      final artists = primary.map((a) => _unescape('${(a as Map)['name']}')).join(', ');
      final title = _unescape('${r['title'] ?? 'Unknown'}');
      final album = _unescape('${info['album'] ?? ''}');
      final art = (r['image'] as String?)?.replaceFirst(RegExp(r'\d+x\d+'), '500x500').replaceFirst('http://', 'https://');
      final secs = int.tryParse('${info['duration'] ?? ''}');
      final duration = secs == null ? null : Duration(seconds: secs);
      final track = Track(
        id: 'saavn:${r['id']}',
        title: title,
        artist: artists.isEmpty ? _unescape('${r['subtitle'] ?? 'Unknown artist'}') : artists,
        album: album.isEmpty ? 'Unknown album' : album,
        origin: TrackOrigin.saavn,
        artUrl: art,
        duration: duration,
        uri: uri,
        pageUrl: r['perma_url'] as String?,
        year: int.tryParse('${r['year'] ?? ''}'),
        downloadExtension: 'm4a',
      );
      out.add(OnlineResult(
        title: title,
        subtitle: [track.artist, if (album.isNotEmpty) album].join(' • '),
        kind: ResultKind.track,
        artUrl: art,
        duration: duration,
        track: track,
        pageUrl: track.pageUrl,
      ));
    }
    return out;
  }
}
