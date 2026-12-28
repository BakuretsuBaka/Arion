import '../core/isrc.dart';
import 'podcast_links.dart';
import 'package:http/http.dart' as http;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/link_text.dart';
import '../core/track.dart';
import '../sources/source.dart';
import 'song_match.dart';

class ImportedSong {
  const ImportedSong(this.title, this.artist, {this.addedAt, this.duration, this.path, this.isrc, this.album});

  /// The release it was on there.
  final String? album;

  /// The recording's own code, where the other service says it.
  final String? isrc;

  /// The file an M3U playlist names, to find your own copy of it.
  final String? path;
  final String title;
  final String artist;

  /// Its length on the other service, when known; helps pick the right
  /// version (not the live take or the music video with an intro).
  final Duration? duration;

  /// When it was saved in the old service ("Added At" in Exportify files).
  final DateTime? addedAt;
  @override
  String toString() => artist.isEmpty ? title : '$artist - $title';
}

class ImportedList {
  const ImportedList(this.name, this.songs, {this.liked = false, this.cut = false});

  /// The link gave only the first songs of it.
  final bool cut;
  final String name;
  final List<ImportedSong> songs;

  /// The file is the user's saved songs ("Liked Songs"), not a playlist: they
  /// go to Liked Songs instead of a new playlist.
  final bool liked;
}

class ImportException implements Exception {
  const ImportException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Reads a playlist from another service (a link, or an exported file) and
/// finds each song in Arion's sources.
class PlaylistImport {
  /// Spotify, Deezer and Apple Music playlist / album links.
  static bool isImportLink(String text) => const {'playlist', 'album'}.contains(_parse(text)?.kind);

  /// A link to an artist, on those three or JioSaavn.
  static bool isArtistLink(String text) => _parse(text)?.kind == 'artist';

  /// Spotify's and Deezer's share links, which only lead on to the real one.
  static bool isShortLink(String text) {
    final uri = Uri.tryParse(text.trim());
    return uri != null && uri.scheme.startsWith('http') && const {'spotify.link', 'link.deezer.com'}.contains(uri.host.toLowerCase()) && uri.path.length > 1;
  }

  /// Where a short link leads, or null when it doesn't end at Spotify or
  /// Deezer. [next] is for tests: the address one address redirects to.
  static Future<String?> resolveShort(String text, {Future<String?> Function(Uri)? next}) async {
    var uri = Uri.parse(text.trim());
    final follow = next ?? _redirect;
    for (var hop = 0; hop < 5; hop++) {
      final to = await follow(uri);
      if (to == null) break;
      uri = uri.resolve(to);
      final host = uri.host.toLowerCase();
      // Only these hosts are followed on, so a link can't send us elsewhere.
      if (_parse('$uri') != null || PodcastLink.parse('$uri') != null) return '$uri';
      if (!const {'spotify.link', 'link.deezer.com', 'spotify.app.link'}.contains(host)) break;
    }
    return null;
  }

  static Future<String?> _redirect(Uri uri) async {
    final request = http.Request('GET', uri)..followRedirects = false;
    request.headers['User-Agent'] = userAgent;
    final res = await httpClient.send(request).timeout(const Duration(seconds: 15));
    await res.stream.listen(null).cancel();
    return res.headers['location'];
  }

  /// The name of the artist behind an artist link. [get] is for tests.
  static Future<String> artistFromLink(String link, {Future<String> Function(Uri)? get}) async {
    final p = _parse(link);
    if (p == null || p.kind != 'artist') throw const ImportException('That song wasn’t found');
    final read = get ?? _get;
    var name = '';
    switch (p.service) {
      case 'spotify':
        final html = await read(Uri.parse('https://open.spotify.com/embed/artist/${Uri.encodeComponent(p.id)}'));
        final m = RegExp(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', dotAll: true).firstMatch(html);
        final e = m == null ? null : (((jsonDecode(m.group(1)!) as Map)['props'] as Map)['pageProps'] as Map)['state']?['data']?['entity'] as Map?;
        name = '${e?['name'] ?? e?['title'] ?? ''}';
      case 'deezer':
        final j = jsonDecode(await read(Uri.parse('https://api.deezer.com/artist/${Uri.encodeComponent(p.id)}'))) as Map;
        name = '${j['name'] ?? ''}';
      case 'apple':
        final country = p.uri.pathSegments.firstOrNull ?? '';
        final j = jsonDecode(await read(Uri.https('itunes.apple.com', '/lookup', {'id': p.id, if (country.length == 2) 'country': country}))) as Map;
        name = '${((j['results'] as List?) ?? const []).whereType<Map>().firstOrNull?['artistName'] ?? ''}';
      default:
        // JioSaavn's address holds the name: "the-weeknd-songs".
        name = p.id.replaceFirst(RegExp(r'-songs$'), '').split('-').where((w) => w.isNotEmpty).join(' ');
    }
    if (name.trim().isEmpty) throw const ImportException('That song wasn’t found');
    return name.trim();
  }

  static bool isAlbumLink(String text) => _parse(text)?.kind == 'album';

  /// A link to one song on those three.
  static bool isSongLink(String text) => _parse(text)?.kind == 'song';

  /// The title, artist and length behind a song link. Throws when it can't be
  /// read. [get] is for tests.
  static Future<ImportedSong> songFromLink(String link, {Future<String> Function(Uri)? get}) async {
    final p = _parse(link);
    if (p == null || p.kind != 'song') throw const ImportException('That song wasn’t found');
    final read = get ?? _get;
    final ImportedSong song;
    switch (p.service) {
      case 'spotify':
        final html = await read(Uri.parse('https://open.spotify.com/embed/track/${Uri.encodeComponent(p.id)}'));
        final m = RegExp(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', dotAll: true).firstMatch(html);
        final e = m == null ? null : (((jsonDecode(m.group(1)!) as Map)['props'] as Map)['pageProps'] as Map)['state']?['data']?['entity'] as Map?;
        final artists = [for (final a in (e?['artists'] as List?) ?? const []) if (a is Map) '${a['name']}'].join(', ');
        song = ImportedSong('${e?['name'] ?? e?['title'] ?? ''}', artists, duration: _ms(e?['duration']));
      case 'deezer':
        final j = jsonDecode(await read(Uri.parse('https://api.deezer.com/track/${Uri.encodeComponent(p.id)}'))) as Map;
        final secs = j['duration'];
        song = ImportedSong('${j['title'] ?? ''}', '${(j['artist'] as Map?)?['name'] ?? ''}',
            duration: secs is num && secs > 0 ? Duration(seconds: secs.round()) : null, isrc: Isrcs.clean(j['isrc']), album: (j['album'] as Map?)?['title'] as String?);
      default:
        // The country in the link decides which store is asked.
        final country = p.uri.pathSegments.firstOrNull ?? '';
        final j = jsonDecode(await read(Uri.https('itunes.apple.com', '/lookup', {
          'id': p.id,
          if (country.length == 2) 'country': country,
        }))) as Map;
        final r = ((j['results'] as List?) ?? const []).whereType<Map>().firstOrNull;
        song = ImportedSong('${r?['trackName'] ?? ''}', '${r?['artistName'] ?? ''}', duration: _ms(r?['trackTimeMillis']));
    }
    if (song.title.isEmpty || song.artist.isEmpty) throw const ImportException('That song wasn’t found');
    return song;
  }

  static ({String service, String kind, String id, Uri uri})? _parse(String text) {
    final uri = readableLink(text.trim());
    if (uri == null || !uri.scheme.startsWith('http')) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
    final seg = uri.pathSegments.where((s) => s.isNotEmpty && !RegExp(r'^(intl-\w+|embed)$').hasMatch(s)).toList();
    bool kind(String s) => s == 'playlist' || s == 'album';
    if (host == 'jiosaavn.com' && seg.length >= 3 && seg[0] == 'artist') {
      return (service: 'saavn', kind: 'artist', id: seg[1], uri: uri);
    }
    if (host == 'open.spotify.com' && seg.length >= 2 && seg[0] == 'artist') {
      return (service: 'spotify', kind: 'artist', id: seg[1], uri: uri);
    }
    if (host == 'open.spotify.com' && seg.length >= 2 && kind(seg[0])) {
      return (service: 'spotify', kind: seg[0], id: seg[1], uri: uri);
    }
    if (host == 'open.spotify.com' && seg.length >= 2 && seg[0] == 'track') {
      return (service: 'spotify', kind: 'song', id: seg[1], uri: uri);
    }
    if (host == 'deezer.com') {
      final a = seg.indexOf('artist');
      if (a >= 0 && a + 1 < seg.length) return (service: 'deezer', kind: 'artist', id: seg[a + 1], uri: uri);
      final t = seg.indexOf('track');
      if (t >= 0 && t + 1 < seg.length) return (service: 'deezer', kind: 'song', id: seg[t + 1], uri: uri);
      final i = seg.indexWhere(kind);
      if (i >= 0 && i + 1 < seg.length) return (service: 'deezer', kind: seg[i], id: seg[i + 1], uri: uri);
    }
    if (host == 'music.apple.com') {
      if (seg.contains('artist') && RegExp(r'^\d+$').hasMatch(seg.last)) return (service: 'apple', kind: 'artist', id: seg.last, uri: uri);
      // A song is shared as its album's link with "?i=", or under /song/.
      final one = uri.queryParameters['i'] ?? (seg.contains('song') ? seg.last : null);
      if (one != null && RegExp(r'^\d+$').hasMatch(one)) return (service: 'apple', kind: 'song', id: one, uri: uri);
      final i = seg.indexWhere(kind);
      if (i >= 0 && seg.length > i + 1) return (service: 'apple', kind: seg[i], id: seg.last, uri: uri);
    }
    return null;
  }

  /// The songs behind a link. Throws [ImportException] with a readable reason.
  static Future<ImportedList> fromLink(String link) async {
    final p = _parse(link);
    if (p == null) throw const ImportException('That link isn’t a playlist or album from Spotify, Deezer or Apple Music.');
    try {
      final list = switch (p.service) {
        'spotify' => await _spotify(p.kind, p.id),
        'deezer' => await _deezer(p.kind, p.id),
        _ => await _apple(p.uri),
      };
      if (list.songs.isEmpty) throw const ImportException('No songs found. Is the playlist public?');
      return list;
    } on ImportException {
      rethrow;
    } catch (_) {
      throw const ImportException('Couldn’t read that playlist. It may be private, or the service changed.');
    }
  }

  static Future<ImportedList> _spotify(String kind, String id) async {
    // The public embed page lists the first songs without any login.
    final html = await _get(Uri.parse('https://open.spotify.com/embed/$kind/$id'));
    final m = RegExp(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', dotAll: true).firstMatch(html);
    if (m == null) throw const ImportException('Couldn’t read that playlist. It may be private.');
    final entity = (((jsonDecode(m.group(1)!) as Map)['props'] as Map)['pageProps'] as Map)['state']?['data']?['entity'] as Map?;
    final tracks = (entity?['trackList'] as List?) ?? const [];
    return ImportedList('${entity?['name'] ?? 'Spotify playlist'}', [
      for (final t in tracks)
        if (t is Map && t['title'] != null)
          ImportedSong('${t['title']}', '${t['subtitle'] ?? ''}', duration: _ms(t['duration'])),
      // The page stops at 100 and doesn't say how many there are.
    ], cut: tracks.length >= 100);
  }

  static Future<ImportedList> _deezer(String kind, String id) async {
    final head = jsonDecode(await _get(Uri.parse('https://api.deezer.com/$kind/$id'))) as Map;
    if (head['error'] != null) throw const ImportException('Couldn’t read that playlist. It may be private.');
    final songs = <ImportedSong>[];
    String? next = 'https://api.deezer.com/$kind/$id/tracks?limit=100';
    while (next != null && songs.length < 2000) {
      final j = jsonDecode(await _get(Uri.parse(next))) as Map;
      for (final t in (j['data'] as List? ?? const [])) {
        t as Map;
        final artist = (t['artist'] as Map?)?['name'] ?? (head['artist'] as Map?)?['name'] ?? '';
        final secs = t['duration'];
        songs.add(ImportedSong('${t['title']}', '$artist', duration: secs is num && secs > 0 ? Duration(seconds: secs.round()) : null, isrc: Isrcs.clean(t['isrc']), album: kind == 'album' ? head['title'] as String? : (t['album'] as Map?)?['title'] as String?));
      }
      next = j['next'] as String?;
    }
    final total = head['nb_tracks'];
    return ImportedList('${head['title'] ?? 'Deezer playlist'}', songs, cut: next != null || total is int && songs.length < total);
  }

  static Future<ImportedList> _apple(Uri uri) async {
    final html = await _get(uri);
    final m = RegExp(r'<script[^>]*id="serialized-server-data"[^>]*>(.*?)</script>', dotAll: true).firstMatch(html);
    if (m == null) throw const ImportException('Couldn’t read that playlist.');
    final songs = <ImportedSong>[];
    final seen = <String>{};
    void walk(Object? o) {
      if (o is Map) {
        final d = o['contentDescriptor'];
        if (o['title'] is String && o['artistName'] is String && d is Map && d['kind'] == 'song') {
          if (seen.add('${d['identifiers']?['storeAdamID'] ?? o['title']}|${o['artistName']}')) {
            songs.add(ImportedSong(o['title'] as String, o['artistName'] as String, duration: _ms(o['duration'])));
          }
        }
        o.values.forEach(walk);
      } else if (o is List) {
        o.forEach(walk);
      }
    }

    walk(jsonDecode(m.group(1)!));
    final title = RegExp(r'<meta property="og:title" content="([^"]*)"').firstMatch(html)?.group(1);
    return ImportedList(_unescape(title ?? 'Apple Music playlist').replaceFirst(RegExp(r' (on|bei|sur|en) Apple Music$'), ''), songs);
  }

  /// Pages as UTF-8 text (some servers don't say so, and umlauts would break).
  static Future<String> _get(Uri uri) async {
    // With a limit on the whole answer: a server can stop halfway through it.
    final res = await httpClient.bufferedRequest('GET', uri, headers: {'User-Agent': userAgent}, timeout: const Duration(seconds: 30));
    if (res.statusCode != 200) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  static String _unescape(String s) =>
      s.replaceAll('&amp;', '&').replaceAll('&quot;', '"').replaceAll('&#39;', '\'').replaceAll('&#x27;', '\'');

  // ---- files ----

  /// An M3U playlist: a file or address a line, each after an optional
  /// "#EXTINF:seconds,Artist - Title".
  static ImportedList fromM3u(String text, {String name = 'Imported playlist'}) {
    final songs = <ImportedSong>[];
    String? info;
    Duration? length;
    for (var line in const LineSplitter().convert(text.replaceFirst('\uFEFF', ''))) {
      line = line.trim();
      if (line.startsWith('#EXT-X-')) throw const ImportException('That is a stream, not a playlist of songs.');
      if (line.startsWith('#PLAYLIST:')) {
        final given = line.substring(10).trim();
        if (given.isNotEmpty) name = given;
      } else if (line.startsWith('#EXTINF:')) {
        final comma = line.indexOf(',');
        if (comma < 0) continue;
        info = line.substring(comma + 1).trim();
        final seconds = double.tryParse(line.substring(8, comma).trim().split(' ').first);
        length = seconds != null && seconds > 0 ? Duration(seconds: seconds.round()) : null;
      } else if (line.isNotEmpty && !line.startsWith('#')) {
        var path = line;
        final uri = Uri.tryParse(line);
        final web = uri != null && (uri.isScheme('http') || uri.isScheme('https'));
        if (uri != null && uri.isScheme('file')) {
          try {
            path = uri.toFilePath(windows: false);
          } catch (_) {
            // Kept as written.
          }
        }
        // Without its own line, the file's name has to say it.
        final file = path.split(RegExp(r'[/\\]')).last.replaceFirst(RegExp(r'\.\w{1,5}$'), '').replaceFirst(RegExp(r'^\d{1,3}[ ._-]+(?=\D)'), '');
        final label = info != null && info.isNotEmpty ? info : file;
        final dash = label.indexOf(' - ');
        if (info != null || !web) {
          songs.add(ImportedSong(
            dash < 0 ? label : label.substring(dash + 3).trim(),
            dash < 0 ? '' : label.substring(0, dash).trim(),
            duration: length,
            path: web ? null : path,
          ));
        }
        info = null;
        length = null;
      }
    }
    if (songs.isEmpty) throw const ImportException('No songs found in that file.');
    return ImportedList(name, songs, liked: looksLikeLikedSongs(name));
  }

  /// Finds your file for a playlist entry by the end of its path, since the
  /// playlist may come from another computer or phone.
  static Track? Function(String path) byPath(Iterable<Track> tracks) {
    List<String> parts(String path) => path.toLowerCase().split(RegExp(r'[/\\]+')).where((s) => s.isNotEmpty && s != '.').toList();
    final index = <String, List<(List<String>, Track)>>{};
    for (final t in tracks) {
      if (t.path case final path?) {
        final own = parts(path);
        if (own.isNotEmpty) (index[own.last] ??= []).add((own, t));
      }
    }
    return (path) {
      final wanted = parts(path);
      if (wanted.isEmpty) return null;
      var best = 0;
      final found = <Track>[];
      for (final (own, track) in index[wanted.last] ?? const <(List<String>, Track)>[]) {
        var same = 0;
        while (same < own.length && same < wanted.length && own[own.length - 1 - same] == wanted[wanted.length - 1 - same]) {
          same++;
        }
        if (same > best) {
          best = same;
          found.clear();
        }
        if (same == best) found.add(track);
      }
      // Two files that fit as well as each other: neither is sure.
      return found.length == 1 ? found.single : null;
    };
  }

  /// Songs from an exported file: CSV (Exportify, TuneMyMusic, Soundiiz …) or
  /// Spotify's own data export (JSON).
  static ImportedList fromFile(String text, {String name = 'Imported playlist'}) {
    final t = text.trim().replaceFirst('﻿', '');
    final songs = t.startsWith('{') || t.startsWith('[') ? _fromJson(t) : _fromCsv(t);
    if (songs.isEmpty) {
      throw const ImportException('Found no songs in that file. It needs a title and an artist column.');
    }
    return ImportedList(name, songs, liked: looksLikeLikedSongs(name));
  }

  /// Names of files that hold someone's saved songs: Exportify's
  /// "liked_songs.csv", Spotify's "YourLibrary.json", "Saved tracks" …
  static bool looksLikeLikedSongs(String name) {
    final n = name.toLowerCase().trim()
        .replaceAll(RegExp(r'[_\-.]+'), ' ')
        .replaceFirst(RegExp(r'\s+(csv|json|txt)$'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    return const {
      'liked songs', 'liked tracks', 'saved songs', 'saved tracks', 'favorite songs',
      'favourite songs', 'yourlibrary', 'your library', 'spotify liked songs',
      'spotify saved tracks', 'lieblingssongs',
    }.contains(n);
  }

  static List<ImportedSong> _fromJson(String text) {
    final songs = <ImportedSong>[];
    void walk(Object? o) {
      if (o is List) {
        o.forEach(walk);
      } else if (o is Map) {
        final title = o['track'] ?? o['trackName'] ?? o['title'] ?? o['name'];
        final artist = o['artist'] ?? o['artistName'] ?? o['artists'];
        // Spotify's own format lists each as {"name": …}.
        String named(Object? a) => '${a is Map ? a['name'] ?? '' : a ?? ''}';
        if (title is String && artist != null && artist is! Map) {
          songs.add(ImportedSong(title, artist is List ? artist.map(named).where((a) => a.isNotEmpty).join(', ') : '$artist',
              duration: _jsonLength(o)));
        } else {
          o.values.forEach(walk);
        }
      }
    }

    walk(jsonDecode(text));
    return songs;
  }

  static List<ImportedSong> _fromCsv(String text) {
    final rows = parseCsv(text);
    if (rows.length < 2) return const [];
    final head = [for (final h in rows.first) h.trim().toLowerCase()];
    int col(List<String> names) {
      for (final n in names) {
        final i = head.indexOf(n);
        if (i >= 0) return i;
      }
      return -1;
    }

    final ti = col(['track name', 'title', 'track', 'song', 'song name', 'name', 'track title']);
    final di = col(['added at', 'added', 'date added']);
    final li = col(['duration (ms)', 'duration_ms', 'duration ms', 'duration', 'length', 'time']);
    final lengthInMs = li >= 0 && head[li].contains('ms');
    final ai = col(['artist name(s)', 'artist name', 'artist', 'artists', 'artist(s)', 'album artist name(s)', 'album artist']);
    if (ti < 0 || ai < 0) return const [];
    return [
      for (final r in rows.skip(1))
        if (r.length > ti && r.length > ai && r[ti].trim().isNotEmpty)
          ImportedSong(r[ti].trim(), r[ai].trim().replaceAll(';', ', '),
              addedAt: di >= 0 && r.length > di ? DateTime.tryParse(r[di].trim()) : null,
              duration: li >= 0 && r.length > li ? parseLength(r[li], inMs: lengthInMs) : null),
    ];
  }

  /// A song length from a file: "215000" (ms), "215" (seconds), "3:35" or
  /// "1:02:03". Null when it can't be read or is implausible.
  static Duration? parseLength(String text, {bool inMs = false}) {
    final t = text.trim();
    if (t.isEmpty) return null;
    Duration? d;
    if (t.contains(':')) {
      final parts = t.split(':').map(int.tryParse).toList();
      if (parts.any((x) => x == null) || parts.length > 3) return null;
      var secs = 0;
      for (final x in parts) {
        secs = secs * 60 + x!;
      }
      d = Duration(seconds: secs);
    } else {
      final n = num.tryParse(t);
      if (n == null || !n.isFinite) return null;
      // Without a unit in the header: anything over 10 hours in seconds is ms.
      d = inMs || n > 36000 ? Duration(milliseconds: n.round()) : Duration(milliseconds: (n * 1000).round());
    }
    return d > Duration.zero && d < const Duration(hours: 10) ? d : null;
  }

  /// A length from JSON: milliseconds (Spotify, Apple Music), or seconds
  /// when the number is too small to be milliseconds of a song.
  static Duration? _jsonLength(Map o) {
    final ms = o['duration_ms'] ?? o['durationMs'];
    return ms != null ? _explicitMs(ms) : _ms(o['duration']);
  }

  /// A field that says it is milliseconds: a 3,000 ms interlude is 3 seconds.
  static Duration? _explicitMs(Object? v) {
    if (v is! num || !v.isFinite || v <= 0 || v >= 36000000) return null;
    return Duration(milliseconds: v.round());
  }

  static Duration? _ms(Object? v) {
    if (v is! num || !v.isFinite || v <= 0 || v >= 36000000) return null;
    return v > 3600 ? Duration(milliseconds: v.round()) : Duration(milliseconds: (v * 1000).round());
  }

  /// A small CSV reader (quotes, "" escapes, commas or semicolons, line breaks in cells).
  static List<List<String>> parseCsv(String text) {
    final firstLine = text.split('\n').first;
    final sep = ';'.allMatches(firstLine).length > ','.allMatches(firstLine).length ? ';' : ',';
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (quoted) {
        if (c == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          cell.write(c);
        }
      } else if (c == '"' && cell.toString().trim().isEmpty) {
        // Only around a whole cell: 12" Mix is just a name.
        quoted = true;
      } else if (c == sep) {
        row.add(cell.toString());
        cell.clear();
      } else if (c == '\n' || c == '\r') {
        if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        if (row.any((x) => x.isNotEmpty)) rows.add(row);
        row = <String>[];
      } else {
        cell.write(c);
      }
    }
    row.add(cell.toString());
    if (row.any((x) => x.isNotEmpty)) rows.add(row);
    return rows;
  }

  // ---- matching ----

  /// Tries the library before searching [sources] a few songs at a time.
  /// [onProgress] gets the number done and [onFound] each song as it is found;
  /// the result follows the input order.
  static Future<List<Track?>> match(
    List<ImportedSong> songs,
    List<OnlineSource> sources, {
    void Function(int done)? onProgress,
    void Function(Track track)? onFound,
    bool Function()? cancelled,
    LibrarySongLookup? findInLibrary,
    Track? Function(String path)? findByPath,
  }) async {
    final out = List<Track?>.filled(songs.length, null);
    var next = 0, done = 0;
    Future<void> worker() async {
      while (next < songs.length && !(cancelled?.call() ?? false)) {
        final i = next++;
        try {
          final song = songs[i];
          out[i] = (song.path == null ? null : findByPath?.call(song.path!)) ??
              findInLibrary?.call(song.title, song.artist, song.duration) ??
              await findSong(song.toString(), sources, duration: song.duration, isrc: song.isrc, album: song.album);
        } catch (e) {
          debugPrint('Could not look up ${songs[i].title}: $e');
        }
        if (out[i] case final track?) onFound?.call(track);
        onProgress?.call(++done);
      }
    }

    await Future.wait([for (var k = 0; k < 4; k++) worker()]);
    return out;
  }
}
