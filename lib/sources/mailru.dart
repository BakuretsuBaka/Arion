import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/track.dart';
import 'source.dart';

/// Music on my.mail.ru: songs its users uploaded. The service hands out plain
/// http addresses, but serves the same files over https.
class MailRuSource extends OnlineSource {
  @override
  String get id => 'mailru';
  @override
  String get name => 'Mail.ru';
  @override
  String get description => 'User uploads on my.mail.ru';
  @override
  IconData get icon => Icons.alternate_email_rounded;

  /// The file's https address, or null if it isn't one of Mail.ru's.
  static String? secureUrl(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    final u = Uri.tryParse(raw.startsWith('//') ? 'https:$raw' : raw);
    if (u == null || u.userInfo.isNotEmpty || !u.host.endsWith('.mail.ru')) return null;
    return u.replace(scheme: 'https').toString();
  }

  static String _text(Object? raw) => '${raw ?? ''}'
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .trim();

  static List<Track> tracksOf(Object? response) {
    final data = response is List ? response.whereType<Map>().firstOrNull : null;
    final out = <Track>[];
    final seen = <String>{};
    for (final s in (data?['MusicData'] as List? ?? const []).whereType<Map>()) {
      final url = secureUrl(s['URL']);
      final file = '${s['File'] ?? ''}';
      final title = _text(s['Name']);
      if (url == null || title.isEmpty || !RegExp(r'^[A-Za-z0-9]+$').hasMatch(file) || '${s['IsRestricted']}' == '1' || !seen.add(file)) {
        continue;
      }
      final seconds = int.tryParse('${s['DurationInSeconds']}');
      final artist = _text(s['Author']);
      // The API says "None" for a missing album.
      final album = _text(s['Album']);
      out.add(Track(
        id: 'mailru:$file',
        title: title,
        artist: artist.isEmpty ? 'Unknown artist' : artist,
        album: album.isEmpty || album == 'None' ? title : album,
        origin: TrackOrigin.mailru,
        artUrl: secureUrl(s['AlbumCoverURL']),
        duration: seconds == null ? null : Duration(seconds: seconds),
        uri: url,
        downloadExtension: 'mp3',
      ));
    }
    return out;
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    const limit = 40;
    final uri = Uri.https('my.mail.ru', '/cgi-bin/my/ajax', {
      'ajax_call': '1',
      'func_name': 'music.search',
      'mna': '',
      'mnb': '',
      'arg_query': query,
      'arg_extended': '1',
      'arg_search_params': jsonEncode({'music': {'limit': limit, 'offset': 0}}),
      'arg_limit': '$limit',
      'arg_offset': '0',
    });
    final res = await httpClient.bufferedRequest('GET', uri, headers: {
      'User-Agent': userAgent,
      'X-Requested-With': 'XMLHttpRequest',
      'Referer': 'https://my.mail.ru/music/search/${Uri.encodeComponent(query)}',
    });
    if (res.statusCode != 200) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
    return [
      for (final t in tracksOf(jsonDecode(utf8.decode(res.bodyBytes))))
        OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: t),
    ];
  }
}
