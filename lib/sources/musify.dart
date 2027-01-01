import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../l10n/tr.dart';
import '../core/track.dart';
import '../core/task_slots.dart';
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
    if (_cookies != null &&
        DateTime.now().difference(_cookiesAt) < const Duration(minutes: 20)) {
      return;
    }
    final res = await httpClient.bufferedRequest(
      'GET',
      Uri.parse(referer),
      headers: {'User-Agent': userAgent},
    );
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
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(songId)) {
      throw Exception('Not a Musify song');
    }
    // The referer is also fetched to start a session, so only a musify.club
    // page may be used; a shared link can carry any pageUrl.
    final page = t.pageUrl;
    final referer = page != null && page.startsWith('$base/')
        ? page
        : '$base/track/$songId';
    for (var attempt = 0; attempt < 2; attempt++) {
      await _session(referer);
      final res = await httpClient.bufferedRequest(
        'GET',
        Uri.parse('$base/api/track/$songId/stream-url'),
        headers: {
          'User-Agent': userAgent,
          'Accept': 'application/json',
          'Referer': referer,
          'X-Requested-With': 'XMLHttpRequest',
          if (_cookies != null && _cookies!.isNotEmpty) 'Cookie': _cookies!,
        },
      );
      if (res.statusCode == 200) {
        final url = parseStreamUrl(res.body);
        if (url != null) return ResolvedStream(url, _mediaHeaders(referer));
      }
      lastStatus = res.statusCode;
      _cookies = null; // session may have expired: refresh once and retry
    }
    throw Exception(
      'Musify did not return a stream for “${t.title}” (HTTP $lastStatus)',
    );
  }

  /// The genres a song's or release's page names: the page's own data first,
  /// else the chips of its facts. The chips elsewhere on the page belong to
  /// other songs.
  static List<String> parseGenres(String body) {
    final doc = html.parse(body);
    for (final script in doc.querySelectorAll('script[type="application/ld+json"]')) {
      try {
        final data = jsonDecode(script.text);
        for (final item in data is List ? data : [data]) {
          final genre = item is Map ? item['genre'] : null;
          if (genre is List) return [for (final g in genre) if (g is String) g];
          if (genre is String) return [genre];
        }
      } catch (_) {
        // Not that one.
      }
    }
    return [for (final chip in doc.querySelectorAll('.track-facts__item--genres .chip-genre')) chip.text.trim()];
  }

  static String? parseStreamUrl(String body) {
    final j = jsonDecode(body);
    final url = j is Map ? j['url'] as String? : null;
    if (url == null || url.isEmpty) return null;
    final clean = url.replaceAll('&amp;', '&');
    return clean.startsWith('http') ? clean : '$base$clean';
  }

  /// The songs listed on a Musify page (search results, artist or release page).
  static List<Track> parseTracks(
    dom.Document doc, {
    bool firstListOnly = false,
  }) {
    final tracks = <Track>[];
    final seen = <String>{};
    final rows = doc.querySelectorAll('.playlist__item[data-song-id]');
    // An album page also lists other songs further down; keep the album's own list.
    final list = firstListOnly && rows.isNotEmpty
        ? rows.where((r) => r.parent == rows.first.parent)
        : rows;
    for (final row in list) {
      final id = row.attributes['data-song-id']!;
      if (!seen.add(id)) continue;
      final title =
          (row.attributes['data-name'] ??
                  row.querySelector('.tracklist__title a')?.text ??
                  '')
              .trim();
      final artist =
          (row.attributes['data-artist'] ??
                  row.querySelector('.tracklist__artist a')?.text ??
                  '')
              .trim();
      final href = row.querySelector('.tracklist__title a')?.attributes['href'];
      final art = _art(
        row.querySelector('[data-art]')?.attributes['data-art'] ??
            row.querySelector('img')?.attributes['src'],
      );
      final duration = _parse(
        row.querySelector('[data-duration]')?.attributes['data-duration'],
      );
      final page = href == null
          ? '$base/track/$id'
          : (href.startsWith('http') ? href : '$base$href');
      tracks.add(
        Track(
          id: 'musify:$id',
          title: title.isEmpty ? 'Unknown' : title,
          artist: artist.isEmpty ? 'Unknown artist' : artist,
          // Search rows carry no album name; file each song as its own single.
          album: title.isEmpty ? 'Unknown album' : title,
          origin: TrackOrigin.musify,
          artUrl: art,
          duration: duration,
          uri: '$scheme$id',
          pageUrl: page,
          downloadExtension: 'mp3',
        ),
      );
    }
    return tracks;
  }

  static String _abs(String u) => u.startsWith('http') ? u : '$base$u';

  /// Artists in the results page: the top card and the artists section.
  static List<OnlineResult> parseArtists(dom.Document doc) {
    final out = <OnlineResult>[];
    final seen = <String>{};
    void add(String? href, String name, String? img) {
      if (href == null || name.isEmpty || !seen.add(href)) return;
      out.add(
        OnlineResult(
          title: name,
          subtitle: 'Artist',
          kind: ResultKind.artist,
          artUrl: _art(img),
          collectionId: href,
          pageUrl: _abs(href),
        ),
      );
    }

    for (final a in doc.querySelectorAll('a[data-entity-type="artist"]')) {
      add(
        a.attributes['href'],
        a.attributes['title'] ?? '',
        a.querySelector('img')?.attributes['src'],
      );
    }
    for (final a in doc.querySelectorAll(
      '.contacts__item a[href^="/artist/"]',
    )) {
      add(
        a.attributes['href'],
        a.attributes['title'] ?? a.querySelector('strong')?.text.trim() ?? '',
        a.querySelector('img')?.attributes['src'],
      );
    }
    return out;
  }

  /// The releases (albums, singles) on an artist page.
  static List<OnlineResult> parseReleases(dom.Document doc) => _releasesIn(doc.querySelectorAll('article.release-thumbnail'));

  static List<OnlineResult> _releasesIn(Iterable<dom.Element> cards) {
    final out = <OnlineResult>[];
    final seen = <String>{};
    for (final r in cards) {
      final a = r.querySelector('.release-thumbnail__title a');
      // The English pages link to "/en/release/…": the same release.
      final href = a?.attributes['href']?.replaceFirst(RegExp(r'^/en/'), '/');
      if (a == null || href == null || !seen.add(href)) continue;
      out.add(
        OnlineResult(
          title: a.text.trim(),
          subtitle:
              r.querySelector('.release-thumbnail__year')?.text.trim() ?? '',
          kind: ResultKind.collection,
          collectionType: 'album',
          artUrl: _art(r.querySelector('img')?.attributes['src']),
          collectionId: href,
          pageUrl: _abs(href),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async => parseArtists(
    html.parse(
      await getText(
        Uri.parse(
          '$base/search?searchText=${Uri.encodeQueryComponent(query)}&type=artist',
        ),
      ),
    ),
  ).take(12).toList();

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    final base = _abs(artist.collectionId ?? artist.pageUrl!);
    // Fifty to a page.
    for (var n = 1; n <= 4; n++) {
      final found = await _parseSearchTracks(await getText(Uri.parse('$base/tracks${n == 1 ? '' : '/page$n'}')));
      if (found.isEmpty) return;
      yield found;
      if (found.length < 50) return;
    }
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    return _artistPageIn(await getText(Uri.parse(_abs(artist.collectionId ?? artist.pageUrl!))), artist.artUrl);
  }

  static Future<ArtistPageData> _artistPageIn(String body, String? artUrl) => Isolate.run(() {
    final doc = html.parse(body);
    return ArtistPageData(
      parseTracks(doc).take(20).toList(),
      parseReleases(doc),
      fans: parseSimilar(doc),
      about: parseAbout(doc),
      members: parseMembers(doc),
      image:
          _art(
            doc
                .querySelector('meta[property="og:image"]')
                ?.attributes['content'],
          ) ??
          artUrl,
    );
  });

  /// The section under the heading [title]: what follows it on the page.
  static dom.Element? _after(dom.Document doc, bool Function(String) title) =>
      doc.querySelectorAll('h2, h3').where((h) => title(h.text.trim())).firstOrNull?.nextElementSibling;

  /// "Often played together", else "More to hear". The site is in Russian,
  /// its "/en/" pages in English.
  static List<OnlineResult> parseSimilar(dom.Document doc) {
    for (final headings in [['С этим часто слушают', 'Often played together'], ['Послушайте также', 'More to hear']]) {
      final out = <OnlineResult>[
        for (final a in _after(doc, headings.contains)?.querySelectorAll('a.artist-chip[href*="/artist/"]') ?? const <dom.Element>[])
          if ((a.attributes['title'] ?? '').trim().isNotEmpty)
            OnlineResult(
              title: a.attributes['title']!.trim(),
              subtitle: 'Artist',
              kind: ResultKind.artist,
              artUrl: _art(a.querySelector('img')?.attributes['src']),
              collectionId: a.attributes['href'],
              pageUrl: _abs(a.attributes['href']!),
            ),
      ];
      if (out.isNotEmpty) return out;
    }
    return const [];
  }

  static String? parseAbout(dom.Document doc) {
    final section = _after(doc, (t) => t.startsWith('About ') || t.startsWith('О ') || t.startsWith('Об '));
    if (section == null) return null;
    final paragraphs = [for (final p in section.querySelectorAll('p')) p.text.trim()].where((p) => p.isNotEmpty);
    final text = paragraphs.isEmpty ? section.text.trim() : paragraphs.join('\n\n');
    return text.isEmpty ? null : text;
  }

  /// The "Band members" section: its groups ("Founding members", "Members"),
  /// each as chips with a picture or a plain list. Either may link to the
  /// member's own page. Someone listed once per stint is one member.
  static List<BandMember> parseMembers(dom.Document doc) {
    final start = doc.querySelectorAll('h2').where((h) => const ['Состав группы', 'Band members'].contains(h.text.trim())).firstOrNull;
    if (start == null) return const [];
    final out = <(String, String), ({List<String> years, String? picture, String? href})>{};
    var group = '';
    void add(String? name, String? years, {String? picture, String? href}) {
      final who = (name ?? '').trim();
      if (who.isEmpty) return;
      final when = (years ?? '').trim().replaceFirst(RegExp(r'^—\s*'), '');
      final had = out[(group, who)];
      out[(group, who)] = (
        years: [...?had?.years, if (when.isNotEmpty && !(had?.years.contains(when) ?? false)) when],
        picture: had?.picture ?? picture,
        href: had?.href ?? (href != null && href.contains('/artist/') ? href : null),
      );
    }

    for (var e = start.nextElementSibling; e != null && e.localName != 'h2'; e = e.nextElementSibling) {
      if (e.localName == 'h3') {
        group = e.text.trim();
        continue;
      }
      for (final chip in e.querySelectorAll('.artist-chip')) {
        add(chip.querySelector('.artist-chip__name')?.text, chip.querySelector('.artist-chip__meta')?.text,
            picture: _art(chip.querySelector('img')?.attributes['src']), href: chip.attributes['href']);
      }
      for (final li in e.querySelectorAll('li')) {
        final link = li.querySelector('a[href*="/artist/"]');
        final spans = li.querySelectorAll('span');
        add(link?.text ?? spans.firstOrNull?.text, link != null ? spans.lastOrNull?.text : (spans.length > 1 ? spans[1].text : null),
            href: link?.attributes['href']);
      }
    }
    return [
      for (final MapEntry(key: (group, name), value: m) in out.entries)
        (
          group: group,
          name: name,
          years: m.years.join(', '),
          picture: m.picture,
          artist: m.href == null
              ? null
              : OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: m.picture, collectionId: m.href, pageUrl: _abs(m.href!)),
        ),
    ];
  }

  /// The release link on a song's page ("/release/…"), the album it's on.
  static ({String href, String title})? releaseOn(dom.Document doc) {
    // The song's "Album" line, else the path above it. Other release links on
    // the page (latest comments, popular releases) are other albums.
    final a = doc.querySelector('a[itemprop="inAlbum"]') ?? doc.querySelector('a[itemprop="item"][href^="/release/"]');
    final href = a?.attributes['href']?.split('#').first;
    if (a == null || href == null || !href.startsWith('/release/')) return null;
    final name = a.querySelector('meta[itemprop="name"]')?.attributes['content'] ?? a.text;
    final title = name.trim();
    return title.isEmpty ? null : (href: href, title: title);
  }

  /// The one song of a song's own page, or null.
  static Track? parseTrackPage(dom.Document doc, String page) {
    final head = doc.querySelector('.track_page[data-name]');
    final id = head?.querySelector('[data-track-id]')?.attributes['data-track-id'];
    final title = head?.attributes['data-name']?.trim() ?? '';
    if (head == null || id == null || title.isEmpty) return null;
    final artist = head.attributes['data-artist']?.trim() ?? '';
    // "PT04M02S"
    final length = RegExp(r'PT(\d+)M(\d+)S').firstMatch(doc.querySelector('meta[itemprop="duration"]')?.attributes['content'] ?? '');
    return Track(
      id: 'musify:$id',
      title: title,
      artist: artist.isEmpty ? 'Unknown artist' : artist,
      album: releaseOn(doc)?.title ?? title,
      albumId: releaseOn(doc)?.href,
      origin: TrackOrigin.musify,
      artUrl: _art(head.querySelector('[data-art]')?.attributes['data-art']),
      duration: length == null ? null : Duration(minutes: int.parse(length[1]!), seconds: int.parse(length[2]!)),
      uri: '$scheme$id',
      pageUrl: page,
      downloadExtension: 'mp3',
    );
  }

  /// The artist of an artist's own page, or null.
  static OnlineResult? parseArtistPage(dom.Document doc, String path) {
    final name = doc.querySelector('h1.entity-title')?.text.trim() ?? '';
    if (name.isEmpty) return null;
    return OnlineResult(
      title: name,
      subtitle: 'Artist',
      kind: ResultKind.artist,
      artUrl: coverOn(doc),
      collectionId: path,
      pageUrl: _abs(path),
    );
  }

  /// The artist a pasted link points at ("/artist/…").
  Future<OnlineResult?> artistAt(String path) async => parseArtistPage(html.parse(await getText(Uri.parse(_abs(path)))), path);

  /// The song a pasted link points at.
  Future<Track?> song(String page) async => parseTrackPage(html.parse(await getText(Uri.parse(page))), page);

  /// [t] with the album its page [doc] names.
  static Track onRelease(Track t, dom.Document doc) {
    final release = releaseOn(doc);
    return release == null ? t : t.copyWith(album: release.title, albumId: release.href);
  }

  // Only the release is remembered, never a song: the same one is asked about
  // as a search row, a download or with a title you changed.
  final _releases = <String, Future<({String href, String title})?>>{};
  final _named = <String, ({String href, String title})>{};

  /// When a page named no album, to ask again later: it may have been a
  /// passing error page.
  final _none = <String, DateTime>{};

  /// A long list asks for many pages; only a couple at once.
  final _releaseSlots = TaskSlots(2);

  static Track _onto(Track t, ({String href, String title}) release) => t.copyWith(album: release.title, albumId: release.href);

  /// [t] with the album already found for it, else as it is.
  Track named(Track t) {
    final found = _named[t.id];
    return found == null || !t.albumIsPlaceholder ? t : _onto(t, found);
  }

  /// [t] with its real album, asked once; as it is when that can't be told.
  Future<Track> withRelease(Track t) async {
    final page = t.pageUrl;
    if (!t.albumIsPlaceholder || page == null) return t;
    if (_none[t.id] case final at? when DateTime.now().difference(at) > const Duration(minutes: 10)) {
      _none.remove(t.id);
      _releases.remove(t.id);
    }
    final release = await (_releases[t.id] ??= () async {
      try {
        final body = await _releaseSlots.run(() => getText(Uri.parse(page)).timeout(const Duration(seconds: 15)));
        final found = await _releaseIn(body);
        found == null ? _none[t.id] = DateTime.now() : _named[t.id] = found;
        return found;
      } catch (_) {
        // Asked again the next time.
        _releases.remove(t.id);
        return null;
      }
    }());
    return release == null ? t : _onto(t, release);
  }

  /// The whole album a song belongs to (search results only carry the song).
  Future<List<Track>> albumOf(Track t) async {
    final page = t.pageUrl;
    if (page == null) return const [];
    final r = await _releaseIn(await getText(Uri.parse(page)));
    if (r == null) return const [];
    return expand(
      OnlineResult(
        title: r.title,
        subtitle: '',
        kind: ResultKind.collection,
        collectionId: r.href,
      ),
    );
  }

  /// The songs of a release (album page).
  /// The songs the home page lists under "Charts".
  static List<OnlineResult> chartSongs(dom.Document home) => [
        for (final t in parseTracks(home))
          // The English page links to "/en/track/…": shared, the song goes by
          // the address Arion opens.
          if (t.copyWith(pageUrl: t.pageUrl?.replaceFirst('$base/en/', '$base/')) case final song)
            OnlineResult(title: song.title, subtitle: song.artist, kind: ResultKind.track, artUrl: song.artUrl, duration: song.duration, pageUrl: song.pageUrl, track: song),
      ];

  /// The releases in one of the home page's rows.
  static List<OnlineResult> releaseRow(dom.Document doc, String row) => _releasesIn(doc.querySelectorAll('$row article.release-thumbnail'));

  /// The playlists on the site's "Playlists" page.
  static List<OnlineResult> parsePlaylists(dom.Document doc) {
    final out = <OnlineResult>[];
    final seen = <String>{};
    for (final a in doc.querySelectorAll('h3 a[href*="/playlist/"]')) {
      final href = a.attributes['href']!.replaceFirst(RegExp(r'^/en/'), '/');
      if (a.text.trim().isEmpty || !seen.add(href)) continue;
      // The picture is linked to the playlist too, beside its title. Never the
      // first one further up: that is another playlist's.
      final art = doc.querySelectorAll('a[href]').where((x) => x.attributes['href'] == a.attributes['href'])
          .map((x) => x.querySelector('img')).nonNulls.firstOrNull;
      out.add(_list(a.text.trim(), href, art: _art(art?.attributes['src'])));
    }
    return out;
  }

  static OnlineResult _list(String title, String path, {String? art}) => OnlineResult(
        title: title,
        subtitle: 'Musify',
        kind: ResultKind.collection,
        collectionType: 'playlist',
        artUrl: art,
        collectionId: path,
        pageUrl: _abs(path),
      );

  /// New releases, charts, playlists and a few moods.
  @override
  Future<List<DiscoverShelf>> discover() async {
    Object? failure;
    Future<dom.Document?> read(String path) async {
      try {
        return html.parse(await getText(Uri.parse('$base/en$path')));
      } catch (e) {
        failure = e;
        return null;
      }
    }

    const moods = [('Workout', 'workout-1'), ('Relax', 'relax-3'), ('Sleep', 'sleep-2')];
    final pages = await Future.wait([read(''), read('/theme'), for (final (_, tag) in moods) read('/tag/$tag')]);
    final shelves = <DiscoverShelf>[];
    void add(String title, List<OnlineResult> items) {
      if (items.isNotEmpty) shelves.add(DiscoverShelf(title, items.take(24).toList(), this));
    }

    if (pages[0] case final home?) {
      add(tr('New releases'), releaseRow(home, '.releases-grid[aria-label="New releases this week"]'));
      add(tr('Popular albums'), releaseRow(home, '#topAlbums'));
      final chart = chartSongs(home);
      if (chart.isNotEmpty) shelves.add(DiscoverShelf(tr('Charts'), chart, this));
    }
    if (pages[1] case final themes?) add(tr('Playlists'), parsePlaylists(themes));
    for (final (i, (mood, _)) in moods.indexed) {
      if (pages[i + 2] case final page?) add(tr(mood), parseReleases(page));
    }
    if (shelves.isEmpty && failure != null) throw failure!;
    return shelves;
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final body = await getText(Uri.parse(_abs(result.collectionId ?? result.pageUrl!)));
    return _releaseTracksIn(body, result);
  }

  static List<Track> parseReleaseTracks(dom.Document doc, OnlineResult result) {
    // A chart or playlist is no album: its songs keep their own names.
    if (result.collectionType == 'playlist') return parseTracks(doc, firstListOnly: true);
    final cover =
        result.artUrl ??
        _art(
          doc.querySelector('meta[property="og:image"]')?.attributes['content'],
        );
    final heading = doc.querySelector('h1')?.text.trim();
    final title = heading == null || heading.isEmpty ? result.title : heading;
    final tracks = parseTracks(doc, firstListOnly: true);
    return [
      for (final (i, t) in tracks.indexed)
        Track(
          id: t.id,
          title: t.title,
          artist: t.artist,
          album: title,
          albumId: result.collectionId,
          origin: t.origin,
          artUrl: t.artUrl ?? cover,
          duration: t.duration,
          uri: t.uri,
          pageUrl: t.pageUrl,
          trackNumber: i + 1,
          downloadExtension: t.downloadExtension,
          explicit: t.explicit,
        ),
    ];
  }

  // Reading a page takes longer than a frame, so it is done beside the
  // interface. Static, so that nothing but the page is sent along.
  static Future<List<Track>> _parseSearchTracks(String body) =>
      Isolate.run(() => parseTracks(html.parse(body)));

  static Future<({String href, String title})?> _releaseIn(String body) => Isolate.run(() => releaseOn(html.parse(body)));

  /// [parseGenres], beside the interface.
  static Future<List<String>> genresIn(String body) => Isolate.run(() => parseGenres(body));

  static Future<String?> _coverIn(String body) => Isolate.run(() => coverOn(html.parse(body)));

  static Future<List<Track>> _releaseTracksIn(String body, OnlineResult result) {
    final OnlineResult(:title, :collectionId, :collectionType, :artUrl) = result;
    return Isolate.run(() => parseReleaseTracks(
      html.parse(body),
      OnlineResult(title: title, subtitle: '', kind: ResultKind.collection, collectionId: collectionId, collectionType: collectionType, artUrl: artUrl),
    ));
  }

  @override
  Future<List<OnlineResult>> search(
    String query, {
    bool withArtwork = true,
  }) async {
    final body = await getText(
      Uri.parse('$base/search?searchText=${Uri.encodeQueryComponent(query)}'),
    );
    final out = <OnlineResult>[];
    final tracks = await _parseSearchTracks(body);
    // Musify hides some covers behind a "censored" placeholder; look those up elsewhere.
    final missing = withArtwork
        ? tracks.where((t) => t.artUrl == null).take(15).toList()
        : const <Track>[];
    final found = await Future.wait(
      missing.map((t) => coverFor(t.rawArtist, t.rawTitle)),
    );
    final covers = {
      for (var i = 0; i < missing.length; i++) missing[i].id: found[i],
    };
    for (var track in tracks) {
      final cover = covers[track.id];
      if (cover != null) track = track.withArt(cover);
      final page = track.pageUrl;
      final duration = track.duration;
      final art = track.artUrl;
      out.add(
        OnlineResult(
          title: track.title,
          subtitle: track.artist,
          kind: ResultKind.track,
          artUrl: art,
          duration: duration,
          pageUrl: page,
          track: track,
        ),
      );
    }
    return out;
  }

  /// Musify's cover URL, or null for its "censored" placeholder / missing art.
  static String? _art(String? raw) {
    if (raw == null ||
        raw.isEmpty ||
        raw.contains('censored') ||
        raw.contains('/images/')) {
      return null;
    }
    return raw.startsWith('http') ? raw : '$base$raw';
  }

  /// The "Musify covers" setting, see [SettingsService.musifyCovers].
  static String covers = 'release';

  static final _sharp = <String, String?>{};

  /// A release's name; Apple adds "- Single" or "- EP" to some.
  static String _release(String s) => s.toLowerCase().replaceFirst(RegExp(r'\s+-\s+(single|ep)$'), '').trim();

  /// Chart and various-artists collections, whose picture says nothing about a
  /// song on them.
  static final _collection = RegExp(r"\bcharts?\b|\btop[ -]?\d+\b|\bhot \d+\b|bravo hits|now that'?s what i call|various artists|\bcompilation\b", caseSensitive: false);

  static String _songKey(String artist, String title, String album) => '$covers|${_plain(artist)}|${_plain(title)}|${_release(album)}';

  /// The large cover among Apple's [results] for a song: the one of the same
  /// release, as another may look different. A song off a chart collection gets
  /// the cover of the release it came from instead.
  static String? songCoverIn(Object? results, String artist, String title, String album, {bool any = false}) {
    final firstArtist = _plain(artist.split(RegExp(r',|&| feat\.? | ft\.? ')).first);
    String? elsewhere;
    for (final r in results is List ? results : const []) {
      if (r is! Map) continue;
      final url = r['artworkUrl100'];
      if (url is! String || !_same(_plain('${r['artistName']}'), firstArtist) || !_same(_plain('${r['trackName']}'), _plain(title))) continue;
      final large = url.replaceFirst('100x100bb', '1000x1000bb');
      if (any || _release('${r['collectionName']}') == _release(album)) return large;
      if (!_collection.hasMatch('${r['collectionName']}')) elsewhere ??= large;
    }
    return _collection.hasMatch(album) ? elsewhere : null;
  }

  static String _plain(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\s*[\(\[].*?[\)\]]'), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static bool _same(String a, String b) =>
      a.isNotEmpty &&
      b.isNotEmpty &&
      (a == b || a.contains(b) || b.contains(a));

  /// Musify's covers are only about 250 px, which looks soft on the Now
  /// Playing screen. iTunes has the same cover large; see [songCoverIn].
  static Future<String?> sharperCover(String artist, String title, String album) async {
    if (covers == 'own') return null;
    final any = covers == 'any';
    final key = _songKey(artist, title, album);
    if (_sharp.containsKey(key)) return _sharp[key];
    try {
      final uri = Uri.https('itunes.apple.com', '/search', {
        'term': '$artist $title',
        'entity': 'song',
        'limit': '5',
      });
      if (_sharp.length >= 150) _sharp.remove(_sharp.keys.first);
      final res = await httpClient.bufferedRequest(
        'GET',
        uri,
        timeout: const Duration(seconds: 5),
      );
      final results =
          (jsonDecode(res.body) as Map<String, dynamic>)['results'] as List? ??
          const [];
      return _sharp[key] = songCoverIn(results, artist, title, album, any: any);
    } catch (_) {
      return null;
    }
  }

  static final _pageCovers = <String, String?>{};

  /// The cover on a song's own page, about 250 px: search results only carry
  /// a 100 px thumbnail.
  static Future<String?> pageCover(Track t) async {
    final page = t.pageUrl;
    if (t.origin != TrackOrigin.musify || page == null) return null;
    if (_pageCovers.containsKey(page)) return _pageCovers[page];
    if (httpClient.offline) return null;
    try {
      final cover = await _coverIn(await getText(Uri.parse(page)));
      if (_pageCovers.length >= 150) _pageCovers.remove(_pageCovers.keys.first);
      return _pageCovers[page] = cover;
    } catch (_) {
      return null;
    }
  }

  static String? coverOn(dom.Document doc) => _art(doc.querySelector('meta[property="og:image"]')?.attributes['content']);

  /// The best cover for a large view: Apple's 1000 px one, else the page's.
  static Future<String?> largeCover(Track t) async => await sharperCover(t.rawArtist, t.rawTitle, t.album) ?? await pageCover(t);

  /// [largeCover] without waiting, when it was already looked up.
  static String? knownLargeCover(Track t) {
    final key = _songKey(t.rawArtist, t.rawTitle, t.album);
    return _sharp.containsKey(key) ? _sharp[key] ?? _pageCovers[t.pageUrl] : null;
  }

  /// The same for an album: [t] is its first song.
  static String? knownAlbumCover(Track t) {
    final key = '${Track.primaryArtist(t.artist).toLowerCase()}|${t.album.trim().toLowerCase()}';
    return covers != 'own' && _sharpAlbums.containsKey(key) ? _sharpAlbums[key] ?? _pageCovers[t.pageUrl] : null;
  }

  static final _sharpAlbums = <String, String?>{};

  /// The large copy of an album's cover from Apple, only for the album with
  /// exactly this artist and name: another edition may look different.
  static Future<String?> sharperAlbumCover(String artist, String album) async {
    if (covers == 'own') return null;
    final first = Track.primaryArtist(artist).toLowerCase();
    final key = '$first|${album.trim().toLowerCase()}';
    if (_sharpAlbums.containsKey(key)) return _sharpAlbums[key];
    if (httpClient.offline) return null;
    try {
      final res = await httpClient.bufferedRequest(
        'GET',
        Uri.https('itunes.apple.com', '/search', {'term': '$first $album', 'entity': 'album', 'limit': '10'}),
        timeout: const Duration(seconds: 5),
      );
      if (_sharpAlbums.length >= 150) _sharpAlbums.remove(_sharpAlbums.keys.first);
      return _sharpAlbums[key] = albumCoverIn((jsonDecode(res.body) as Map)['results'], first, album);
    } catch (_) {
      return null;
    }
  }

  static String? albumCoverIn(Object? results, String artist, String album) {
    for (final r in results is List ? results : const []) {
      if (r is! Map) continue;
      final url = r['artworkUrl100'];
      if (url is String &&
          '${r['artistName']}'.toLowerCase() == artist.toLowerCase() &&
          '${r['collectionName']}'.toLowerCase() == album.trim().toLowerCase()) {
        return url.replaceFirst('100x100bb', '1000x1000bb');
      }
    }
    return null;
  }

  static final _covers = <String, String?>{};
  static final _coverSlots = TaskSlots(8);
  static final _pendingCovers = <String, Future<String?>>{};

  /// What [coverFor] found already, without asking.
  static String? knownCover(String artist, String title) => _covers['${artist.toLowerCase()}|${title.toLowerCase()}'];

  /// Album art from the public iTunes Search API, cached per song.
  static Future<String?> coverFor(String artist, String title) {
    final key = '${artist.toLowerCase()}|${title.toLowerCase()}';
    if (_covers.containsKey(key)) return Future.value(_covers[key]);
    return _pendingCovers.putIfAbsent(key, () {
      return _coverSlots
          .run(() => _fetchCover(key, artist, title))
          .whenComplete(() {
            _pendingCovers.remove(key);
          });
    });
  }

  static Future<String?> _fetchCover(
    String key,
    String artist,
    String title,
  ) async {
    if (httpClient.offline) return null;
    try {
      final uri = Uri.https('itunes.apple.com', '/search', {
        'term': '$artist $title',
        'entity': 'song',
        'limit': '1',
      });
      final res = await httpClient.bufferedRequest(
        'GET',
        uri,
        timeout: const Duration(seconds: 4),
      );
      final results =
          (jsonDecode(res.body) as Map<String, dynamic>)['results'] as List? ??
          const [];
      final url = results.isEmpty
          ? null
          : results.first['artworkUrl100'] as String?;
      if (_covers.length >= 500) _covers.remove(_covers.keys.first);
      return _covers[key] = url?.replaceFirst('100x100bb', '600x600bb');
    } catch (_) {
      return null;
    }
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
