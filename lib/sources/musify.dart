import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../core/track.dart';
import 'resolver.dart';
import 'source.dart';

/// musify.club — search by scraping the results page; audio comes from the
/// site's own player endpoint, which hands out short-lived signed MP3 links,
/// so tracks carry a `musify:<id>` placeholder that is resolved at play time.
class MusifySource extends OnlineSource {
  static const base = 'https://musify.club';
  static const scheme = 'musify:';

  String? _cookies;
  int? lastStatus;
  DateTime _cookiesAt = DateTime(0);

  @override
  String get id => 'musify';
  @override
  String get name => 'Musify';
  @override
  String get description => 'musify.club';
  @override
  IconData get icon => Icons.library_music_rounded;

  /// Collects the session cookies a browser gets when it opens a page.
  Future<void> _session(String referer) async {
    if (_cookies != null && DateTime.now().difference(_cookiesAt) < const Duration(minutes: 20)) return;
    final res = await httpClient.get(Uri.parse(referer), headers: {'User-Agent': userAgent});
    final raw = res.headers['set-cookie'];
    if (raw != null) {
      // Multiple cookies arrive comma-joined; keep only the name=value parts.
      _cookies = raw
          .split(RegExp(r',(?=\s*[A-Za-z0-9_.\-]+=)'))
          .map((c) => c.split(';').first.trim())
          .where((c) => c.contains('='))
          .join('; ');
    }
    _cookiesAt = DateTime.now();
  }

  /// Headers the media server expects (same session as the page that asked).
  Map<String, String> _mediaHeaders(String referer) => {
        'User-Agent': userAgent,
        'Referer': referer,
        'Origin': base,
        if (_cookies != null && _cookies!.isNotEmpty) 'Cookie': _cookies!,
      };

  /// Resolves a `musify:<id>` track to a playable MP3 URL with its headers.
  Future<ResolvedStream> stream(Track t) async {
    final songId = t.uri!.substring(scheme.length);
    final referer = t.pageUrl ?? '$base/track/$songId';
    for (var attempt = 0; attempt < 2; attempt++) {
      await _session(referer);
      final res = await httpClient.get(Uri.parse('$base/api/track/$songId/stream-url'), headers: {
        'User-Agent': userAgent,
        'Accept': 'application/json',
        'Referer': referer,
        'X-Requested-With': 'XMLHttpRequest',
        if (_cookies != null && _cookies!.isNotEmpty) 'Cookie': _cookies!,
      });
      if (res.statusCode == 200) {
        final url = parseStreamUrl(res.body);
        if (url != null) return ResolvedStream(url, _mediaHeaders(referer));
      }
      lastStatus = res.statusCode;
      _cookies = null; // session may have expired: refresh once and retry
    }
    throw Exception('Musify did not return a stream for “${t.title}” (HTTP $lastStatus)');
  }

  static String? parseStreamUrl(String body) {
    final j = jsonDecode(body);
    final url = j is Map ? j['url'] as String? : null;
    if (url == null || url.isEmpty) return null;
    final clean = url.replaceAll('&amp;', '&');
    return clean.startsWith('http') ? clean : '$base$clean';
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    final doc = html.parse(await getText(Uri.parse('$base/search?searchText=${Uri.encodeQueryComponent(query)}')));
    final out = <OnlineResult>[];
    final seen = <String>{};
    for (final row in doc.querySelectorAll('.playlist__item[data-song-id]')) {
      final id = row.attributes['data-song-id']!;
      if (!seen.add(id)) continue;
      final title = (row.attributes['data-name'] ?? row.querySelector('.tracklist__title a')?.text ?? '').trim();
      final artist = (row.attributes['data-artist'] ?? row.querySelector('.tracklist__artist a')?.text ?? '').trim();
      final href = row.querySelector('.tracklist__title a')?.attributes['href'];
      final art = row.querySelector('[data-art]')?.attributes['data-art'] ?? row.querySelector('img')?.attributes['src'];
      final duration = _parse(row.querySelector('[data-duration]')?.attributes['data-duration']);
      final page = href == null ? '$base/track/$id' : (href.startsWith('http') ? href : '$base$href');
      final track = Track(
        id: 'musify:$id',
        title: title.isEmpty ? 'Unknown' : title,
        artist: artist.isEmpty ? 'Unknown artist' : artist,
        origin: TrackOrigin.musify,
        artUrl: art,
        duration: duration,
        uri: '$scheme$id',
        pageUrl: page,
        downloadExtension: 'mp3',
      );
      out.add(OnlineResult(
        title: track.title,
        subtitle: track.artist,
        kind: ResultKind.track,
        artUrl: art,
        duration: duration,
        pageUrl: page,
        track: track,
      ));
    }
    return out;
  }

  static Duration? _parse(String? s) {
    if (s == null) return null;
    final p = s.split(':').map(int.tryParse).toList();
    if (p.any((e) => e == null)) return null;
    var secs = 0;
    for (final v in p) {
      secs = secs * 60 + v!;
    }
    return Duration(seconds: secs);
  }
}
