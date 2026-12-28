import '../l10n/tr.dart';
import '../core/names.dart';
import '../core/song_tags.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../core/track.dart';
import '../core/upload_title.dart';
import 'resolver.dart';
import 'source.dart';

/// Bandcamp. Search uses the site's own suggestion API; songs and albums are
/// read from their public pages. Playing and downloading use the 128 kbps MP3
/// a song's page streams.
class BandcampSource extends OnlineSource {
  /// Songs carry `bandcamp:<song page>`, resolved to a fresh link when played.
  static const scheme = 'bandcamp:';
  static const _search = 'https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic';

  @override
  String get id => 'bandcamp';
  @override
  String get name => 'Bandcamp';
  @override
  String get description => 'Independent artists on bandcamp.com';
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
  Future<List<OnlineResult>> search(String query) async {
    final found = await _find(query, 't');
    await UploadTitle.check([for (final e in found) '${e['name']}']);
    return [
      for (final e in found)
        if (isPage('${e['item_url_path']}')) _trackResult(_found(e)),
    ];
  }

  static Track _found(Map<String, dynamic> e) {
    // A label's account uploads songs by others, naming them in the title.
    final (artist, title) = UploadTitle.of('${e['name']}', account: e['band_name']?.toString());
    return Track(
            id: 'bandcamp:${e['id']}',
            title: title,
            artist: artist,
            album: '${e['album_name'] ?? title}',
            origin: TrackOrigin.bandcamp,
            artUrl: art(e['art_id']) ?? e['img'] as String?,
            uri: '$scheme${e['item_url_path']}',
            pageUrl: '${e['item_url_path']}',
            downloadExtension: 'mp3',
    );
  }

  static OnlineResult _trackResult(Track t) => OnlineResult(
    title: t.title,
    subtitle: t.artist,
    kind: ResultKind.track,
    artUrl: t.artUrl,
    track: t,
    pageUrl: t.pageUrl,
  );

  static const _discover = 'https://bandcamp.com/api/discover/1/discover_web';

  /// Bandcamp's best-selling releases, as its front page lists them.
  @override
  Future<List<DiscoverShelf>> discover() async {
    final res = await httpClient.bufferedRequest(
      'POST',
      Uri.parse(_discover),
      headers: {'User-Agent': userAgent, 'Content-Type': 'application/json'},
      body: jsonEncode({'category_id': 0, 'tag_norm_names': <String>[], 'geoname_id': 0, 'slice': 'top', 'cursor': '*', 'size': 24, 'include_result_types': ['a']}),
    );
    if (res.statusCode != 200) throw Exception('bandcamp.com returned HTTP ${res.statusCode}');
    final releases = bestSellers(await parseJsonMap(utf8.decode(res.bodyBytes)));
    return [if (releases.isNotEmpty) DiscoverShelf(tr('Best-selling'), releases, this)];
  }

  static List<OnlineResult> bestSellers(Map<String, dynamic> json) => [
    for (final e in json['results'] as List? ?? const [])
      if (e is Map && e['title'] is String && isPage('${e['itemUrl']}'.split('?').first))
        OnlineResult(
          title: e['title'] as String,
          subtitle: '${e['albumArtist'] ?? e['bandName'] ?? ''}',
          kind: ResultKind.collection,
          artUrl: art((e['primaryImage'] as Map?)?['imageId']),
          collectionId: '${e['itemUrl']}'.split('?').first,
          pageUrl: '${e['itemUrl']}'.split('?').first,
        ),
  ];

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

  @override
  Future<List<OnlineResult>> searchArtists(String query) async => parseArtists(await _find(query, 'b'));

  static List<OnlineResult> parseArtists(List<Map<String, dynamic>> found) => [
    for (final e in found)
      if (isPage('${e['item_url_root']}'))
        OnlineResult(
          title: '${e['name']}',
          subtitle: 'Artist',
          kind: ResultKind.artist,
          artUrl: e['img'] as String?,
          collectionId: _musicPage('${e['item_url_root']}'),
          pageUrl: _musicPage('${e['item_url_root']}'),
        ),
  ];

  /// The releases page of the account [url] is on. The bare address can show
  /// a single release instead.
  static String _musicPage(String url) => 'https://${Uri.parse(url).host}/music';

  /// The account a song is on is its artist's, unless a label uploaded it.
  /// Several artists here can share a name.
  @override
  Future<OnlineResult?> artistOf(Track t, String name) async {
    final uri = t.uri ?? '';
    final page = [?t.pageUrl, if (uri.startsWith(scheme)) uri.substring(scheme.length)].where(isPage).firstOrNull;
    if (page == null) return null;
    try {
      final account = await artistAt(_musicPage(page));
      if (account == null) return null;
      // A name of only signs has nothing left to compare once normalized.
      final wanted = normalizeName(name);
      final same = wanted.isEmpty ? account.title.trim() == name.trim() : normalizeName(account.title) == wanted;
      return same ? account : null;
    } catch (_) {
      return null; // Searched for by name.
    }
  }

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
          _pageTrack(data, s, page, isAlbum: isAlbum, current: current, year: year),
    ];
  }

  static Track _pageTrack(Map<String, dynamic> data, Map<String, dynamic> s, String page, {required bool isAlbum, required Map current, String? year}) {
    final (artist, title) = UploadTitle.of('${s['title']}', given: s['artist']?.toString(), account: data['artist']?.toString());
    return Track(
            id: 'bandcamp:${s['track_id'] ?? s['id']}',
            title: title,
            artist: artist,
            album: '${isAlbum ? current['title'] : title}',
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
    );
  }

  Future<List<Track>> album(String page) async {
    if (!isPage(page)) return const [];
    final body = await getText(Uri.parse(page));
    final data = pageData(body);
    await UploadTitle.check([for (final s in data['trackinfo'] as List? ?? const []) if (s is Map) '${s['title']}']);
    final tracks = tracksOf(data, page);
    final tags = keywordsOf(body);
    for (final t in tracks) {
      SongTags.remember(t.id, [tags]);
    }
    return tracks;
  }

  /// The tags of an album or song page.
  static List<String> keywordsOf(String body) {
    try {
      final script = html.parse(body).querySelector('script[type="application/ld+json"]')?.text;
      final words = script == null ? null : (jsonDecode(script) as Map)['keywords'];
      return words is List ? words.whereType<String>().toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  /// An artist's releases, from their "/music" page.
  static ({OnlineResult artist, List<OnlineResult> releases})? parseArtistPage(String body, String page) {
    final doc = html.parse(body);
    String? meta(String name) => doc.querySelector('meta[property="og:$name"]')?.attributes['content']?.trim();
    final name = meta('site_name') ?? '';
    if (name.isEmpty) return null;
    OnlineResult release(String title, String link, String? art) => OnlineResult(
      title: title,
      subtitle: name,
      kind: ResultKind.collection,
      artUrl: art,
      collectionId: link,
      pageUrl: link,
    );
    final releases = <OnlineResult>[];
    for (final item in doc.querySelectorAll('li.music-grid-item')) {
      final href = item.querySelector('a')?.attributes['href'];
      final label = item.querySelector('.title');
      final title = label?.nodes.firstOrNull?.text?.trim() ?? '';
      if (href == null || title.isEmpty) continue;
      final link = Uri.parse(page).resolve(href).replace(query: null).toString().replaceFirst(RegExp(r'\?$'), '');
      if (!isPage(link)) continue;
      // Further down the page the pictures load late, from "data-original".
      final image = item.querySelector('img');
      releases.add(release(title, link, image?.attributes['data-original'] ?? image?.attributes['src']));
    }
    // With a single release, "/music" is that release's own page.
    final only = meta('url');
    if (releases.isEmpty && only != null && isPage(only)) releases.add(release(meta('title') ?? name, only, meta('image')));
    return (
      artist: OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: meta('image'), collectionId: page, pageUrl: page),
      releases: releases,
    );
  }

  Future<OnlineResult?> artistAt(String page) async => isPage(page) ? parseArtistPage(await getText(Uri.parse(page)), page)?.artist : null;

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    // A page lists releases only: each is opened for its songs.
    for (final release in page.collections.take(10)) {
      try {
        yield await expand(release);
      } catch (_) {
        // One release that can't be read doesn't end the others.
      }
    }
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final page = artist.collectionId ?? '';
    final body = isPage(page) ? await getText(Uri.parse(page)) : null;
    final found = body == null ? null : parseArtistPage(body, page);
    return ArtistPageData(const [], found?.releases ?? const [], image: artist.artUrl, merch: body == null ? null : merchPage(body, page), support: found == null ? null : (label: null, url: '${Uri.parse(page).resolve('/music')}'), about: body == null ? null : bioOf(body));
  }

  /// The text beside the artist's picture, with where they are from.
  static String? bioOf(String body) {
    final doc = html.parse(body);
    final bio = doc.querySelector('#bio-text');
    // The rest of a long bio is there, hidden behind "more".
    for (final more in bio?.querySelectorAll('.peekaboo-link, .peekaboo-ellipsis') ?? const []) {
      more.remove();
    }
    final text = [
      doc.querySelector('#band-name-location .location')?.text.trim() ?? '',
      (bio?.text ?? '').replaceAll(RegExp(r'[ \t]+'), ' ').trim(),
    ].where((part) => part.isNotEmpty).join('\n\n');
    return text.isEmpty ? null : text;
  }

  /// The shop page, when [body]'s menu links one.
  static String? merchPage(String body, String page) =>
      body.contains('href="/merch"') ? '${Uri.parse(page).resolve('/merch')}' : null;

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
