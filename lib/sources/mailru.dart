import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/task_slots.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/deezer_catalog.dart';
import 'source.dart';

/// Music on my.mail.ru: songs its users uploaded. The service hands out plain
/// http addresses, but serves the same files over https.
class MailRuSource extends OnlineSource {
  MailRuSource({DeezerCatalog? catalog, Future<List<Track>> Function(String query)? find})
    : _catalog = catalog ?? DeezerCatalog.shared,
      _find = find;

  final DeezerCatalog _catalog;
  final Future<List<Track>> Function(String query)? _find;

  /// The album [t] is on, as Mail.ru uploads. Mail.ru has no albums, only a
  /// name its uploaders typed, so the song list comes from the catalog and
  /// each song is then looked for. Songs nobody uploaded are left out.
  Future<List<Track>> albumOf(Track t) async {
    final find = _find ?? _songs;
    final slots = TaskSlots(4);
    Future<List<Track>> search(String query) =>
        slots.run(() => find(query)).catchError((Object _) => <Track>[]);
    final artist = Track.primaryArtist(t.artist);
    final album = await _catalog.albumOf(t);
    if (album == null) {
      // Not in the catalog: the uploads that name the same album.
      final named = DeezerCatalog.plain(t.album);
      final more = [
        for (final x in await search('$artist ${t.album}'))
          if (x.id != t.id && DeezerCatalog.plain(x.album) == named && DeezerCatalog.artistOf(x.rawArtist) == DeezerCatalog.artistOf(t.rawArtist)) x,
      ];
      final seen = {DeezerCatalog.plain(t.rawTitle)};
      return [t, ...more.where((x) => seen.add(DeezerCatalog.plain(x.rawTitle)))];
    }
    final songs = await _catalog.songsOf(album.id);
    final pool = [...await search('$artist ${album.title}'), ...await search(artist)];
    Track? pick(CatalogSong song, List<Track> from) {
      final title = DeezerCatalog.plain(song.title);
      bool fits(Track x) =>
          (DeezerCatalog.plain(x.rawTitle) == title || DeezerCatalog.plain(x.title) == title) &&
          DeezerCatalog.artistOf(x.rawArtist) == DeezerCatalog.artistOf(song.artist) &&
          DeezerCatalog.sameLength(x.duration, song.length);
      // The upload you came from, for its own song.
      if (fits(t)) return t;
      int off(Track x) => x.duration == null ? 1 << 30 : (x.duration! - song.length).abs().inMilliseconds;
      return (from.where(fits).toList()..sort((a, b) => off(a) - off(b))).firstOrNull;
    }

    final found = await Future.wait([
      for (final song in songs)
        () async {
          return pick(song, pool) ?? pick(song, await search('$artist ${song.title}'));
        }(),
    ]);
    final out = [
      for (final (i, x) in found.indexed)
        if (x != null) x.copyWith(album: album.title, artUrl: album.cover, trackNumber: i + 1),
    ];
    if (out.every((x) => x.id != t.id)) out.insert(0, t.copyWith(album: album.title, artUrl: album.cover));
    return out;
  }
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

  /// The song's own page, as its links name it.
  static String? shareLink(Track t) {
    final file = t.origin == TrackOrigin.mailru ? RegExp(r'^mailru:([a-f0-9]{32})$').firstMatch(t.id)?.group(1) : null;
    return file == null ? null : 'https://my.mail.ru/music/songs/$file';
  }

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

  /// The song a "/music/songs/…" page is about. The page holds its details as
  /// data in its source.
  static Track? songOnPage(String page, String file) {
    final at = page.indexOf(RegExp('"track": *\\{"file":"$file"'));
    if (at < 0) return null;
    final part = page.substring(at, at + 3000 > page.length ? page.length : at + 3000);
    String? value(String key) {
      final m = RegExp('"$key":("(?:[^"\\\\]|\\\\.)*")').firstMatch(part);
      try {
        return m == null ? null : jsonDecode(m[1]!) as String;
      } catch (_) {
        return null;
      }
    }

    final url = secureUrl(value('url'));
    final title = _text(value('name'));
    if (url == null || title.isEmpty) return null;
    final artist = _text(value('author'));
    return Track(
      id: 'mailru:$file',
      title: title,
      artist: artist.isEmpty ? 'Unknown artist' : artist,
      album: title,
      origin: TrackOrigin.mailru,
      uri: url,
      downloadExtension: 'mp3',
    );
  }

  Future<Track?> song(String file) async {
    final found = songOnPage(await getText(Uri.https('my.mail.ru', '/music/songs/$file')), file);
    if (found == null) return null;
    // The search also knows its length, album and cover.
    try {
      return (await _songs('${found.artist} ${found.title}')).where((t) => t.id == found.id).firstOrNull ?? found;
    } catch (_) {
      return found;
    }
  }

  /// The songs of an album or playlist page, and its name. Each row carries
  /// the same details as a search result.
  static (String, List<Track>) listOnPage(String page, {required bool album}) {
    var name = _text(RegExp(r'og:title" content="([^"]*)"').firstMatch(page)?.group(1));
    // "Artist - Album (2001)".
    String? artist;
    int? year;
    if (album) {
      final parts = RegExp(r'^(.*?) - (.*?)(?: \((\d{4})\))?$').firstMatch(name);
      if (parts != null) {
        artist = parts[1];
        name = parts[2]!;
        year = int.tryParse(parts[3] ?? '');
      }
    }
    final rows = <Map<String, dynamic>>[];
    for (final m in RegExp(r'<script class="data-song" type="text/plain">(.*?)</script>', dotAll: true).allMatches(page)) {
      try {
        final j = jsonDecode(m[1]!) as Map<String, dynamic>;
        rows.add({
          'File': j['file'], 'URL': j['url'], 'Name': j['name'], 'Author': j['author'] ?? artist,
          'Album': album ? name : j['album'], 'AlbumCoverURL': j['albumCoverURL'],
          'DurationInSeconds': j['durationInSeconds'],
        });
      } catch (_) {
        // One unreadable row doesn't lose the others.
      }
    }
    final tracks = tracksOf([{'MusicData': rows}]);
    return (name, [
      for (final (i, t) in tracks.indexed) album ? t.copyWith(trackNumber: i + 1, year: year) : t,
    ]);
  }

  /// The album or playlist at "/music/[kind]/[slug]".
  Future<(String, List<Track>)> list(String kind, String slug) async =>
      listOnPage(await getText(Uri(scheme: 'https', host: 'my.mail.ru', pathSegments: ['music', kind, slug])), album: kind == 'albums');

  static String _attribute(String raw) => raw.replaceAll('&#037;', '%').replaceAll('&amp;', '&');

  static String _segment(String raw) {
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }

  static OnlineResult _person(String name, {String? art}) => OnlineResult(
    title: name,
    subtitle: 'Artist',
    kind: ResultKind.artist,
    artUrl: art,
    collectionId: name,
    pageUrl: Uri(scheme: 'https', host: 'my.mail.ru', pathSegments: ['music', 'artists', name]).toString(),
  );

  /// The artist's picture on any of their pages.
  static String? avatarOnPage(String page) {
    final raw = RegExp(r'class="data-artist"[^>]*>.*?"AvatarURL":\s*"([^"]*)"', dotAll: true).firstMatch(page)?.group(1);
    return raw == null ? null : secureUrl(_attribute(raw));
  }

  /// The albums and playlists an artist page shows.
  static List<OnlineResult> setsOnPage(String page, String artist) {
    final out = <OnlineResult>[];
    final seen = <String>{};
    for (final item in page.split('class="b-music__albums--list__item"').skip(1)) {
      final link = RegExp(r'href="/music/(albums|playlists)/([^"/]+)"[^>]*class="t-music__h2[^"]*"[^>]*>([^<]+)<').firstMatch(item);
      if (link == null || !seen.add('${link[1]}/${link[2]}')) continue;
      final cover = RegExp(r'data-src="([^"]+)"').firstMatch(item)?.group(1);
      final year = RegExp(r'__year">\s*(\d{4})\s*<').firstMatch(item)?.group(1);
      out.add(OnlineResult(
        title: _text(link[3]),
        subtitle: year ?? artist,
        kind: ResultKind.collection,
        collectionType: link[1] == 'albums' ? 'album' : 'playlist',
        artUrl: cover == null ? null : secureUrl(_attribute(cover)),
        collectionId: '${link[1]}/${_segment(link[2]!)}',
        pageUrl: 'https://my.mail.ru/music/${link[1]}/${link[2]}',
      ));
    }
    return out;
  }

  static final _similar = RegExp(
    r'''__similar-artists__item"[^>]*>\s*<a href="/music/artists/([^"]+)"(?:[^>]*?style="background-image: url\('([^']+)'\))?''',
  );

  /// The "similar artists" of an artist page.
  static List<OnlineResult> similarOnPage(String page) {
    final seen = <String>{};
    return [
      for (final m in _similar.allMatches(page))
        if (seen.add(m[1]!)) _person(_text(_segment(m[1]!)), art: m[2] == null ? null : secureUrl(_attribute(m[2]!))),
    ];
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async {
    String plain(String s) => s.trim().toLowerCase();
    final named = (await _songs(query)).where((t) => plain(t.artist) == plain(query)).firstOrNull;
    return [if (named != null) _person(named.artist)];
  }

  /// The top songs, albums and similar artists from my.mail.ru's artist page.
  /// A name it has no page for still gets the songs a search finds.
  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final name = artist.collectionId ?? artist.title;
    Future<String> page([String? part]) => getText(Uri(scheme: 'https', host: 'my.mail.ru', pathSegments: ['music', 'artists', name, ?part]))
        .catchError((Object _) => '');
    final parts = await Future.wait([page(), page('top'), page('albums')]);
    final [main, top, albums] = parts;
    var songs = listOnPage(top, album: false).$2;
    if (songs.isEmpty) songs = await byArtist(name);
    final sets = setsOnPage(albums, artist.title);
    return ArtistPageData(
      songs,
      sets.isEmpty ? setsOnPage(main, artist.title) : sets,
      image: avatarOnPage(main) ?? avatarOnPage(top) ?? artist.artUrl,
      fans: similarOnPage(main),
    );
  }

  /// The playlists a front or genre page lists.
  static List<OnlineResult> playlistsOn(String page) {
    final out = <OnlineResult>[];
    final seen = <String>{};
    String text(String raw) {
      try {
        return _text(jsonDecode('"$raw"'));
      } catch (_) {
        return _text(raw);
      }
    }

    for (final m in RegExp(r'"playlistURL":"/music/playlists/((?:[^"\\/]|\\.)+)","displayedName":"((?:[^"\\]|\\.)*)"(?:,"displayedCoverURL__2x":"([^"]*)")?').allMatches(page)) {
      final slug = _segment(m[1]!), name = text(m[2]!);
      if (name.isEmpty || !seen.add(slug)) continue;
      out.add(OnlineResult(
        title: name,
        subtitle: 'Mail.ru',
        kind: ResultKind.collection,
        collectionType: 'playlist',
        artUrl: secureUrl(m[3]),
        collectionId: 'playlists/$slug',
        pageUrl: Uri(scheme: 'https', host: 'my.mail.ru', pathSegments: ['music', 'playlists', slug]).toString(),
      ));
    }
    return out;
  }

  /// Recommended songs, the newest playlists and a few moods.
  @override
  Future<List<DiscoverShelf>> discover() async {
    Object? failure;
    Future<String> read(List<String> path) async {
      try {
        return await getText(Uri(scheme: 'https', host: 'my.mail.ru', pathSegments: ['music', ...path]));
      } catch (e) {
        failure = e;
        return '';
      }
    }

    const moods = [('Relax', 'relax'), ('Romantic', 'romantic'), ('Holiday', 'holiday')];
    final pages = await Future.wait([read(['recommendations']), read(const []), for (final (_, genre) in moods) read(['genre', genre])]);
    final shelves = <DiscoverShelf>[];
    void add(String title, List<OnlineResult> items) {
      if (items.isNotEmpty) shelves.add(DiscoverShelf(title, items.take(24).toList(), this));
    }

    add(tr('Recommended songs'), [
      for (final t in listOnPage(pages[0], album: false).$2)
        OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: t),
    ]);
    add(tr('New playlists'), playlistsOn(pages[1]));
    for (final (i, (mood, _)) in moods.indexed) {
      add(tr(mood), playlistsOn(pages[i + 2]));
    }
    if (shelves.isEmpty && failure != null) throw failure!;
    return shelves;
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final id = result.collectionId ?? '';
    final slash = id.indexOf('/');
    return slash < 0 ? const [] : (await list(id.substring(0, slash), id.substring(slash + 1))).$2;
  }

  Future<List<Track>> byArtist(String name) async {
    final wanted = name.trim().toLowerCase();
    return (await _songs(name)).where((t) => t.artist.toLowerCase().contains(wanted)).toList();
  }

  @override
  Future<List<OnlineResult>> search(String query) async => [
    for (final t in await _songs(query))
      OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: t),
  ];

  Future<List<Track>> _songs(String query) async {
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
    return tracksOf(jsonDecode(utf8.decode(res.bodyBytes)));
  }
}
