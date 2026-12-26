import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/link_text.dart';
import '../core/game_soundtrack.dart';
import '../core/track.dart';
import 'resolver.dart';
import 'source.dart';

/// KHInsider game soundtracks, through the khinsider.squid.wtf mirror's API
/// (the main site sits behind a browser check). Songs carry a
/// `khinsider:<song page>` uri that is resolved to the MP3 on the file server
/// at play / download time.
class KhinsiderSource extends OnlineSource {
  KhinsiderSource({Future<String> Function(Uri)? fetch, bool Function()? preferFlac})
    : _fetch = fetch ?? _fetchFromMirror,
      _preferFlac = preferFlac ?? (() => false);

  /// Asked each time a song is played or downloaded.
  final bool Function() _preferFlac;

  static const base = 'https://khinsider.squid.wtf';
  static const scheme = 'khinsider:';
  final Future<String> Function(Uri) _fetch;

  @override
  bool get findsSongs => false;

  @override
  String get id => 'khinsider';
  @override
  String get name => 'KHInsider';
  @override
  String get description => 'Game soundtracks (downloads.khinsider.com)';
  @override
  IconData get icon => Icons.sports_esports_rounded;

  Future<Map<String, dynamic>> _get(String path, Map<String, String> query) async =>
      jsonDecode(await _fetch(Uri.parse('$base$path').replace(queryParameters: query))) as Map<String, dynamic>;

  /// The mirror fetches from KHInsider on demand: a search it hasn't seen
  /// before can take ~45 s, and its gateway sometimes gives up first (HTTP
  /// 502/503/504) while still finishing the work, so a retry a moment later
  /// usually succeeds straight away.
  static Future<String> _fetchFromMirror(Uri uri) async {
    const busy = {502, 503, 504, 520, 522, 524};
    for (var attempt = 0;; attempt++) {
      final res = await httpClient.get(uri, headers: {'User-Agent': userAgent}).timeout(const Duration(seconds: 60));
      if (res.statusCode == 200) return res.body;
      if (!busy.contains(res.statusCode)) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
      if (attempt >= 2) {
        throw Exception('The KHInsider mirror (${uri.host}) is overloaded right now '
            '(HTTP ${res.statusCode}). Try again in a minute.');
      }
      await Future.delayed(Duration(seconds: 2 * (attempt + 1)));
    }
  }

  /// Search returns albums only; songs are found by opening an album.
  @override
  Future<List<OnlineResult>> search(String query) async => const [];

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async {
    final j = await _get('/api/search', {'q': query});
    return [
      for (final i in ((j['items'] as List?) ?? const []).take(30).cast<Map<String, dynamic>>())
        OnlineResult(
          title: '${i['title']}',
          subtitle: [i['albumType'], i['year']].where((x) => x != null && '$x'.isNotEmpty).join(' • '),
          kind: ResultKind.collection,
          artUrl: (i['icon'] as String?)?.replaceFirst('/thumbs_small/', '/thumbs/'),
          collectionId: i['url'] as String?,
          pageUrl: i['url'] as String?,
          console: _console(i),
        ),
    ];
  }

  /// The names in a list of platforms, written either way.
  static List<String> _platforms(Object? list) => [
        if (list is List)
          for (final item in list)
            if (item is String) item else if (item is Map && item['name'] is String) item['name'] as String,
      ];

  /// The consoles of a search result: the ones it names, else the one a
  /// game rip's address ends with.
  static String? _console(Map<String, dynamic> item) {
    final named = _platforms(item['platforms']).join(', ');
    if (named.isNotEmpty) return named;
    if (item['albumType'] != 'Gamerip') return null;
    return khinsiderGamePlatform('${item['title']}', item['url'] as String?);
  }

  @override
  Future<List<DiscoverShelf>> discover() async {
    final body = await _fetch(Uri.parse('$base/api/latest-home?limit=24'));
    final items = [
      for (final i in (jsonDecode(body) as List).cast<Map<String, dynamic>>())
        OnlineResult(
          title: '${i['title']}',
          subtitle: [i['albumType'], i['year']].where((x) => x != null && '$x'.isNotEmpty).join(' • '),
          kind: ResultKind.collection,
          artUrl: (i['image'] as String?)?.replaceFirst('/thumbs_small/', '/thumbs/'),
          collectionId: i['url'] as String?,
          pageUrl: i['url'] as String?,
        ),
    ];
    return [DiscoverShelf('New game soundtracks', items, this)];
  }

  static Duration? _duration(String? s) {
    if (s == null || !RegExp(r'^\d+(:\d+)+$').hasMatch(s)) return null;
    var secs = 0;
    for (final part in s.split(':')) {
      secs = secs * 60 + int.parse(part);
    }
    return Duration(seconds: secs);
  }

  /// The song whose own page is [page], from its album.
  Future<Track?> song(String page) async {
    // File names are sometimes escaped twice over.
    String plain(String url) {
      var text = url;
      for (var i = 0; i < 3 && text.contains('%'); i++) {
        final next = unescaped(text);
        if (next == text) break;
        text = next;
      }
      return text;
    }

    final wanted = plain(page);
    final songs = await album(page.substring(0, page.lastIndexOf('/')));
    return songs.where((t) => t.pageUrl != null && plain(t.pageUrl!) == wanted).firstOrNull;
  }

  /// All songs of an album (its downloads.khinsider.com URL).
  Future<List<Track>> album(String url) async {
    final j = await _get('/api/album', {'url': url});
    final albumName = '${j['name'] ?? 'Unknown album'}';
    final artist = [j['albumArtist'], j['primaryArtist'], j['composers'], j['publisher']]
        .whereType<String>()
        .firstWhere((s) => s.trim().isNotEmpty, orElse: () => 'Unknown artist');
    final cover = j['coverUrl'] as String?;
    final year = int.tryParse('${j['year'] ?? ''}');
    final platform = j['albumType'] == 'Gamerip'
        ? khinsiderGamePlatform(albumName, url, platforms: _platforms(j['platforms']))
        : null;
    final named = _platforms(j['platforms']).join(', ');
    return [
      for (final t in ((j['tracks'] as List?) ?? const []).cast<Map<String, dynamic>>())
        if (t['url'] case final String page)
          Track(
            id: 'khinsider:$page',
            title: '${t['title'] ?? 'Untitled'}',
            artist: artist,
            album: albumName,
            albumId: url,
            gameRipPlatform: platform,
            consoles: named.isEmpty ? null : named,
            origin: TrackOrigin.khinsider,
            artUrl: cover,
            duration: _duration(t['duration'] as String?),
            trackNumber: t['number'] as int?,
            year: year,
            uri: '$scheme$page',
            pageUrl: page,
            downloadExtension: 'mp3',
          ),
    ];
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async =>
      result.collectionId == null ? const [] : album(result.collectionId!);

  /// The MP3 on KHInsider's file server for a `khinsider:` track, or its FLAC
  /// when you asked for FLAC and the album has one.
  Future<ResolvedStream> stream(Track t) async {
    final j = await _get('/api/resolve', {'url': t.uri!.substring(scheme.length)});
    final flac = j['flac'];
    final mp3 = _preferFlac() && flac is String && flac.isNotEmpty ? flac : j['mp3'] as String? ?? j['directUrl'] as String?;
    if (mp3 == null) throw Exception('KHInsider has no file for this song');
    return ResolvedStream(mp3, {'User-Agent': userAgent});
  }
}
