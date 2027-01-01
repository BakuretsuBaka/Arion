import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../core/link_text.dart';
import '../core/game_soundtrack.dart';
import '../core/track.dart';
import '../services/game_songs.dart';
import '../services/search_ranking.dart';
import 'api_host_pool.dart' show SourceHttpException;
import 'direct_link.dart';
import 'resolver.dart';
import 'source.dart';

/// The files a song's page offers, and the names it gives.
typedef _SongPage = ({String mp3, String? flac, String title, String album});

/// KHInsider game soundtracks, through the khinsider.squid.wtf mirror's API
/// (the main site's search and albums sit behind a browser check). Songs carry
/// a `khinsider:<song page>` uri that is resolved to the MP3 on the file server
/// at play / download time. A song's own page has no such check, so its files
/// are read there first and the mirror is only asked when that fails.
class KhinsiderSource extends OnlineSource {
  KhinsiderSource({Future<String> Function(Uri)? fetch, Future<String?> Function(Uri)? fetchPage, bool Function()? preferFlac, Future<LinkedTags?> Function(Uri)? tagsOf, this.songs, this.read})
    : _fetch = fetch ?? _fetchFromMirror,
      _fetchPage = fetchPage ?? _fetchFromSite,
      _tagsOf = tagsOf ?? DirectLink.tagsOf,
      _preferFlac = preferFlac ?? (() => false);

  /// Asked each time a song is played or downloaded.
  final bool Function() _preferFlac;

  /// The list of its songs, once you have downloaded it.
  final KhinsiderSongs? songs;

  /// The albums Arion has read before.
  final ReadGames? read;

  /// What a search finds changes with the list.
  @override
  Object? get configKey => songs?.from;

  static const base = 'https://khinsider.squid.wtf';
  static const scheme = 'khinsider:';
  final Future<String> Function(Uri) _fetch;

  /// What a file says about itself, read from its start.
  final Future<LinkedTags?> Function(Uri) _tagsOf;

  /// A page of KHInsider itself; null when it has none there.
  final Future<String?> Function(Uri) _fetchPage;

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
      final res = await httpClient.bufferedRequest('GET', uri, headers: {'User-Agent': userAgent}, timeout: const Duration(seconds: 60));
      if (res.statusCode == 200) return res.body;
      if (!busy.contains(res.statusCode)) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
      if (attempt >= 2) {
        throw Exception('The KHInsider mirror (${uri.host}) is overloaded right now '
            '(HTTP ${res.statusCode}). Try again in a minute.');
      }
      await Future.delayed(Duration(seconds: 2 * (attempt + 1)));
    }
  }

  static Future<String?> _fetchFromSite(Uri uri) async {
    final res = await httpClient.bufferedRequest('GET', uri, headers: {'User-Agent': userAgent}, timeout: const Duration(seconds: 8));
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw SourceHttpException(uri, res.statusCode);
    return res.body;
  }

  /// What the song page at [address] offers. Null when there is no such song;
  /// throws when the site can't be asked.
  Future<_SongPage?> _songPage(String address) async {
    final uri = Uri.parse(address);
    if (uri.scheme != 'https' || uri.host != 'downloads.khinsider.com') return null;
    final body = await _fetchPage(uri);
    if (body == null) return null;
    final document = html.parse(body);
    String? file(String extension) {
      for (final link in document.querySelectorAll('#pageContent a[href], audio[src]')) {
        final url = Uri.tryParse(link.attributes['href'] ?? link.attributes['src'] ?? '');
        // Links back to song pages end in .mp3 too.
        if (url != null && url.scheme == 'https' && url.host != uri.host && url.path.toLowerCase().endsWith(extension)) return '$url';
      }
      return null;
    }

    final mp3 = file('.mp3');
    // A page for a song that isn't there says so with a normal status.
    if (mp3 == null) return null;
    final names = document.querySelectorAll('.song-metadata b');
    return (
      mp3: mp3,
      flac: file('.flac'),
      title: names.length == 2 ? names[1].text.trim() : '',
      album: names.length == 2 ? names[0].text.trim() : '',
    );
  }

  /// The site finds albums only: songs come from the albums read before, and
  /// from the list of all songs where you have it.
  @override
  Future<List<OnlineResult>> search(String query) async {
    final known = await read?.search(TrackOrigin.khinsider, query) ?? const <Track>[];
    final listed = await songs?.search(query) ?? const <Track>[];
    String key(Track t) => '${t.albumId}\n${t.rawTitle.toLowerCase()}';
    final seen = {for (final t in known) key(t)};
    // A name the list has twice in one game (two discs) stays twice: an album
    // read doesn't say which disc its song is from.
    final times = <String, int>{};
    for (final t in listed) {
      times.update(key(t), (n) => n + 1, ifAbsent: () => 1);
    }
    return [
      for (final t in rank(query, [...known, ...listed.where((t) => !seen.contains(key(t)) || times[key(t)]! > 1)], (t) => (t.title, t.album)))
        OnlineResult(title: t.title, subtitle: t.album, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: t),
    ];
  }

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => _listed(await _find(query));

  Future<List<Map<String, dynamic>>> _find(String query) async =>
      (((await _get('/api/search', {'q': query}))['items'] as List?) ?? const []).cast<Map<String, dynamic>>();

  static bool _byFans(Map<String, dynamic> item) => const ['Arrangement', 'Remix', 'Inspired By'].contains(item['albumType']);

  /// What games themselves sound like, for a radio: most of what a search
  /// finds is arrangements and remixes. Those are only taken when [album], where
  /// the radio starts, is one too.
  Future<List<OnlineResult>> soundtracks(String query, {String? album}) async {
    final items = await _find(query);
    final own = items.where((i) => i['url'] == album).firstOrNull;
    return _listed(own != null && _byFans(own) ? items : items.where((i) => !_byFans(i)));
  }

  static List<OnlineResult> _listed(Iterable<Map<String, dynamic>> items) => [
      for (final i in items.take(30))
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

    // A link to a song of the list, as one not played yet is shared.
    if (_place.firstMatch(page) case final place?) page = await _pageOfListed(page, place);
    final wanted = plain(page);
    final game = page.substring(0, page.lastIndexOf('/'));
    final listed = album(game).then<Track?>(
      (songs) => songs.where((t) => t.pageUrl != null && plain(t.pageUrl!) == wanted).firstOrNull,
    );
    // The album says more than the song's own page, but the mirror can take
    // most of a minute, or not answer at all.
    Track? late;
    listed.then((t) => late = t).ignore();
    try {
      if (await listed.timeout(patience) case final t?) return t;
    } catch (_) {
      // The song's page may still answer.
    }
    final own = await _songPage(page).catchError((Object _) => null);
    if (own == null || own.title.isEmpty) return listed;
    // The page names no artist, and has no cover: most files do.
    LinkedTags? tags;
    try {
      tags = await _tagsOf(Uri.parse(own.mp3)).timeout(patience);
    } catch (e) {
      debugPrint('Could not read the details in a KHInsider file: ${e.runtimeType}');
    }
    // The mirror answered meanwhile after all.
    if (late case final t?) return t;
    final artist = cleanTag(tags?.artist ?? '');
    return Track(
      id: '$scheme$page',
      title: own.title,
      artist: artist.isEmpty ? 'Unknown artist' : artist,
      album: own.album.isEmpty ? 'Unknown album' : own.album,
      albumId: game,
      artBytes: tags?.cover,
      duration: tags?.duration,
      year: tags?.year,
      trackNumber: tags?.trackNumber,
      origin: TrackOrigin.khinsider,
      uri: '$scheme$page',
      pageUrl: page,
      downloadExtension: 'mp3',
    );
  }

  /// How long a pasted link waits for the mirror before the song's own page
  /// has to do.
  @visibleForTesting
  Duration patience = const Duration(seconds: 6);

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
    final songs = [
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
    final listedAs = _asSaved(url, songs);
    unawaited(read?.note(url, listedAs));
    _albumsRead.add(url);
    onRead?.call(listedAs);
    return listedAs;
  }

  /// Told of every album's songs: one saved while the mirror was away gets
  /// what it lacks from them.
  void Function(List<Track> songs)? onRead;

  final _albumsRead = <String>{};
  final _albumsTried = <String, DateTime>{};

  /// Whether [t] was opened from its own page only, or has gaps like one that
  /// was.
  static bool lacksDetails(Track t) =>
      t.origin == TrackOrigin.khinsider && (t.rawArtist == 'Unknown artist' || t.artUrl == null);

  /// [t] with what it lacks from [full], the same song as its album lists it.
  static Track filled(Track t, Track full) => t.copyWith(
    artist: t.rawArtist == 'Unknown artist' ? full.rawArtist : null,
    album: t.album == 'Unknown album' ? full.album : null,
    artUrl: t.artUrl ?? full.artUrl,
    duration: t.duration ?? full.duration,
    year: t.year ?? full.year,
    trackNumber: t.trackNumber ?? full.trackNumber,
    gameRipPlatform: t.gameRipPlatform ?? full.gameRipPlatform,
    consoles: t.consoles ?? full.consoles,
  );

  /// Reads the album of [t] if [t] lacks details, for [onRead] to fill them
  /// in. Once is enough for an album that was read, as it may not say more
  /// itself; a mirror that didn't answer is left alone for ten minutes.
  Future<void> completeLater(Track t) async {
    final game = t.albumId;
    if (!lacksDetails(t) || game == null || _albumsRead.contains(game)) return;
    final now = DateTime.now();
    if (_albumsTried[game] case final at? when now.difference(at) < const Duration(minutes: 10)) return;
    _albumsTried[game] = now;
    try {
      await album(game);
    } catch (e) {
      debugPrint('KHInsider’s mirror still has no details: ${e.runtimeType}');
    }
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async =>
      result.collectionId == null ? const [] : album(result.collectionId!);

  /// The MP3 on KHInsider's file server for a `khinsider:` track, or its FLAC
  /// when you asked for FLAC and the album has one.
  Future<ResolvedStream> stream(Track t) async {
    var page = t.uri!.substring(scheme.length);
    if (_place.firstMatch(page) case final place?) page = await _pageOfListed(page, place);
    try {
      if (await _songPage(page) case final own?) return _file(own.mp3, own.flac);
    } catch (e) {
      debugPrint('KHInsider’s song page did not answer: ${e.runtimeType}');
    }
    final j = await _get('/api/resolve', {'url': page});
    final mp3 = j['mp3'] as String? ?? j['directUrl'] as String?;
    final flac = j['flac'];
    if (mp3 == null && !(_preferFlac() && flac is String && flac.isNotEmpty)) throw Exception('KHInsider has no file for this song');
    return _file(mp3 ?? '', flac);
  }

  /// A song of the list, by its place: the album's address, then
  /// "#disc-number-title". A song page has another "/" instead.
  static final _place = RegExp(r'^(https://[^/]+/game-soundtracks/album/[^/#]+)#(\d+)-(\d+)-(.+)$');
  final _pages = <String, String>{};

  /// The page of a song from the list. Most file names follow one of a few
  /// patterns, and trying those is quicker than the mirror, which has to have
  /// the rest.
  Future<String> _pageOfListed(String place, RegExpMatch parts) async {
    if (_pages[place] case final known?) return known;
    final disc = int.parse(parts[2]!), number = int.parse(parts[3]!), title = Uri.decodeComponent(parts[4]!);
    final album = parts[1]!;
    String two(int n) => '$n'.padLeft(2, '0');
    // The title alone last: a song of that name can be on two discs.
    final names = {
      if (disc > 0) ...['$disc-${two(number)}. $title', '$disc-${two(number)} $title', '$disc${two(number)}. $title', '$disc-${two(number)} - $title'],
      for (final n in {two(number), '$number'.padLeft(3, '0'), '$number'}) ...['$n. $title', '$n $title', '$n - $title'],
      title,
    };
    try {
      for (final name in names) {
        // The site writes file names escaped twice.
        final page = '$album/${Uri.encodeComponent(Uri.encodeComponent('$name.mp3'))}';
        if (await _songPage(page) != null) return _pages[place] = page;
      }
    } catch (e) {
      debugPrint('KHInsider’s song pages did not answer: ${e.runtimeType}');
    }
    final wanted = title.toLowerCase();
    final same = [
      for (final t in await this.album(album))
        if (t.rawTitle.toLowerCase() == wanted) t,
    ];
    var likely = [for (final t in same) if (t.trackNumber == number) t];
    if (likely.isEmpty) likely = same;
    // The same name and number on two discs: only the file's name tells.
    if (likely.length > 1 && disc > 0) likely = [for (final t in likely) if (_ofDisc(t.pageUrl, disc)) t];
    final song = likely.firstOrNull;
    if (song?.pageUrl == null) throw Exception('KHInsider has no file for this song');
    return _pages[place] = song!.pageUrl!;
  }

  /// Whether the file at [page] is named as one of disc [disc]: "2-01 …" or
  /// "201. …".
  static bool _ofDisc(String? page, int disc) {
    var name = page?.substring(page.lastIndexOf('/') + 1) ?? '';
    try {
      name = Uri.decodeComponent(Uri.decodeComponent(name));
    } catch (_) {
      // Read as it is.
    }
    return RegExp('^$disc(-|[0-9]{2}(?![0-9]))').hasMatch(name);
  }

  /// Songs you saved from the list of all songs, of the album at [url].
  List<Track> Function(String url)? savedFromList;

  /// [songs] with those you saved from the list under the ids you saved them
  /// by, so that they aren't two songs here and there.
  List<Track> _asSaved(String url, List<Track> songs) {
    final saved = savedFromList?.call(url) ?? const <Track>[];
    if (saved.isEmpty) return songs;
    final out = [...songs];
    for (final kept in saved) {
      final place = _place.firstMatch(kept.id.substring(scheme.length));
      if (place == null) continue;
      final disc = int.parse(place[2]!), number = int.parse(place[3]!);
      var at = [
        for (final (i, t) in songs.indexed)
          if (t.rawTitle.toLowerCase() == kept.rawTitle.toLowerCase() && (number == 0 || t.trackNumber == null || t.trackNumber == number)) i,
      ];
      if (at.length > 1 && disc > 0) at = [for (final i in at) if (_ofDisc(songs[i].pageUrl, disc)) i];
      if (at.length != 1) continue;
      final song = songs[at.single];
      out[at.single] = song.copyWith(id: kept.id, uri: kept.uri, pageUrl: kept.pageUrl, discNumber: kept.discNumber);
    }
    return out;
  }

  ResolvedStream _file(String mp3, Object? flac) =>
      ResolvedStream(_preferFlac() && flac is String && flac.isNotEmpty ? flac : mp3, {'User-Agent': userAgent});
}
