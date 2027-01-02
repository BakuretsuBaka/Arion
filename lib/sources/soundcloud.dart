import '../l10n/tr.dart';
import '../core/featured.dart';
import '../core/song_tags.dart';
import '../core/isrc.dart';
import '../core/play_counts.dart';
import '../core/errors.dart';
import '../core/request_cancellation.dart';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/genres.dart';
import '../core/track.dart';
import '../core/upload_title.dart';
import '../services/song_match.dart';
import '../services/ytdlp.dart';
import 'soundcloud_web.dart';
import 'source.dart';

/// SoundCloud — search asks its web API, and yt-dlp when that fails. Audio is
/// resolved as for YouTube, see DirectStreams.
class SoundCloudSource extends OnlineSource implements IsrcLookup {
  SoundCloudSource(this.ytdlp, {SoundCloudWeb? web}) : web = web ?? SoundCloudWeb();
  final YtDlp ytdlp;
  final SoundCloudWeb web;

  @override
  String get id => 'soundcloud';
  @override
  String get name => 'SoundCloud';
  @override
  String get description => 'soundcloud.com via yt-dlp';
  @override
  IconData get icon => Icons.cloud_rounded;

  static String? _art(Map<String, dynamic> e) {
    final thumbs = e['thumbnails'] as List?;
    if (thumbs == null || thumbs.isEmpty) return null;
    final best = thumbs.cast<Map>().where((t) => t['id'] == 't500x500').firstOrNull ?? thumbs.last as Map;
    return best['url'] as String?;
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    final cancellation = RequestCancellation.current;
    try {
      // Not yt-dlp first: starting it takes seconds, the same answer here.
      return [for (final t in await _webSearch(query).timeout(_patience)) _result(t)];
    } catch (error) {
      if (cancellation?.isCancelled ?? false) rethrow;
      logError('SoundCloud search failed, asking yt-dlp', error);
    }
    final entries = await ytdlp.flatSearch('scsearch20:$query');
    await _check(entries);
    final results = <OnlineResult>[];
    for (final e in entries) {
      final page = e['webpage_url'] as String? ?? e['url'] as String?;
      if (page == null) continue;
      final secs = (e['duration'] as num?)?.toDouble();
      // Skip 30-second previews of tracks that are only streamable with Go+.
      if (secs != null && secs > 29 && secs < 31) continue;
      results.add(_result(_track(e, page)));
    }
    return results;
  }

  /// yt-dlp still needs its time after this gave up.
  static const _patience = Duration(seconds: 5);

  static OnlineResult _result(Track t) => OnlineResult(
    title: t.title,
    subtitle: t.artist,
    kind: ResultKind.track,
    artUrl: t.artUrl,
    duration: t.duration,
    track: t,
    pageUrl: t.pageUrl,
  );

  Future<List<Track>> _webSearch(String query) async {
    final found = await web.get('/search/tracks', {'q': query, 'limit': '20'});
    final songs = _maps((found as Map)['collection']);
    await _check(songs);
    return [for (final j in songs) ?webTrack(j)];
  }

  static Future<void> _check(Iterable<Object?> entries) => UploadTitle.check([
    for (final e in entries)
      if (e is Map && e['title'] is String) e['title'] as String,
  ]);

  /// Who the song is by and what it's called.
  static (String, String) _names(Map e) {
    String? text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final listed = [for (final a in e['artists'] as List? ?? const []) ?text(a)];
    return UploadTitle.of(
      text(e['title']) ?? 'Untitled',
      given: listed.isNotEmpty ? listed.join(', ') : text(e['artist']),
      account: text(e['uploader']),
    );
  }

  Track _track(Map<String, dynamic> e, String page) {
    final secs = (e['duration'] as num?)?.toDouble();
    final (artist, title) = _names(e);
    return Track(
      id: 'sc:${e['id']}',
      title: title,
      artist: artist,
      album: title,
      origin: TrackOrigin.soundcloud,
      artUrl: _art(e),
      duration: secs == null ? null : Duration(milliseconds: (secs * 1000).round()),
      uri: 'ytdlp:$page',
      pageUrl: page,
      downloadExtension: 'm4a',
      // The genre the uploader chose, which SoundCloud also lists as "genres".
      genres: cleanGenres([
        e['genre'] as String?,
        for (final g in e['genres'] as List? ?? const []) if (g is String) g,
      ]),
    );
  }

  /// How many songs of a list are read before it is shown.
  static const firstSongs = 30;

  /// The first songs of a set or an artist, with the list's name, and whether
  /// there are more (see [rest]). Each song is read on its own, as the quick
  /// listing has no titles.
  Future<(String?, List<Track>, bool)> list(String url, {required bool artist}) async {
    final json = await _read(['--playlist-end', '$firstSongs'], artist ? '$url/tracks' : url);
    final (name, tracks) = listOf(json, artist: artist);
    final total = json['playlist_count'];
    final more = !artist && (total is int ? total > firstSongs : (json['entries'] as List? ?? const []).length >= firstSongs);
    return (name, tracks, more);
  }

  /// The songs of a set after its first ones. Slow for a long set.
  Future<List<Track>> rest(String url) async =>
      listOf(await _read(['--playlist-start', '${firstSongs + 1}'], url), artist: false).$2;

  Future<Map<String, dynamic>> _read(List<String> range, String url) async {
    final out = await ytdlp.run(['-q', '--no-warnings', '--ignore-errors', ...range, '-J', '--', url]);
    final json = jsonDecode(out) as Map<String, dynamic>;
    await _check(json['entries'] as List? ?? const []);
    return json;
  }

  (String?, List<Track>) listOf(Map<String, dynamic> json, {required bool artist}) {
    final tracks = [
      for (final e in json['entries'] as List? ?? const [])
        if (e is Map && e['title'] != null && e['webpage_url'] is String) _track(e.cast<String, dynamic>(), e['webpage_url'] as String),
    ];
    // An artist's list is named "<name> (Tracks)", after the account.
    final title = artist
        ? [for (final e in json['entries'] as List? ?? const []) if (e is Map) e['uploader']].whereType<String>().firstOrNull
        : json['title'] as String?;
    return (title, tracks);
  }

  /// A track from its soundcloud.com link.
  Future<Track> fromLink(String url) async {
    final e = await ytdlp.info(url);
    await _check([e]);
    return _track(e, (e['webpage_url'] as String?) ?? url);
  }

  // ---- artists ----

  static String? _big(Object? url) => url is String ? url.replaceFirst('-large.', '-t500x500.') : null;

  static List<Map<String, dynamic>> _maps(Object? list) => [
    for (final e in list is List ? list : const [])
      if (e is Map) e.cast<String, dynamic>(),
  ];

  Future<List<Map<String, dynamic>>> _collectionOf(String path, [int limit = 20]) async =>
      _maps(((await web.get(path, {'limit': '$limit'})) as Map)['collection']);

  /// A song as the web API describes it; null for one that only plays as a
  /// preview or not at all.
  Track? webTrack(Map<String, dynamic> j) {
    final page = j['permalink_url'];
    if (page is! String || j['title'] is! String || j['policy'] == 'SNIP' || j['policy'] == 'BLOCK') return null;
    final user = j['user'] as Map?;
    final length = (j['full_duration'] ?? j['duration']) as num?;
    PlayCounts.remember('sc:${j['id']}', j['playback_count']);
    Isrcs.remember('sc:${j['id']}', (j['publisher_metadata'] as Map?)?['isrc']);
    SongTags.remember('sc:${j['id']}', [j['genre'], SongTags.soundCloud(j['tag_list'])]);
    return _track({
      'id': '${j['id']}',
      'title': j['title'],
      'uploader': user?['username'],
      'artist': (j['publisher_metadata'] as Map?)?['artist'],
      'duration': length == null ? null : length / 1000,
      'genre': j['genre'],
      'thumbnails': [{'url': ?_big(j['artwork_url'] ?? user?['avatar_url'])}],
    }, page);
  }

  /// The songs of [list], with their details filled in, in its order. A set
  /// or station names most of its songs by number only.
  Future<List<Track>> _filled(Object? list) async {
    final songs = _maps(list);
    final missing = [for (final s in songs) if (s['title'] == null) '${s['id']}'];
    final found = <String, Map<String, dynamic>>{};
    for (var i = 0; i < missing.length; i += 50) {
      final part = missing.sublist(i, i + 50 > missing.length ? missing.length : i + 50);
      for (final t in _maps(await web.get('/tracks', {'ids': part.join(',')}))) {
        found['${t['id']}'] = t;
      }
    }
    final full = [for (final s in songs) ?(s['title'] != null ? s : found['${s['id']}'])];
    await _check(full);
    return [for (final s in full) ?webTrack(s)];
  }

  static OnlineResult? _person(Map<String, dynamic> u) {
    final page = u['permalink_url'], name = u['username'];
    if (page is! String || name is! String) return null;
    return OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: _big(u['avatar_url']), collectionId: '${u['id']}', pageUrl: page);
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async {
    final users = _maps(((await web.get('/search/users', {'q': query, 'limit': '10'})) as Map)['collection'])
        .where((u) => (u['track_count'] as num? ?? 0) > 0)
        .toList();
    // Anyone can take a name: the verified account goes first.
    return [
      for (final verified in [true, false])
        for (final u in users)
          if ((u['verified'] == true) == verified) ?_person(u),
    ];
  }

  /// The artists SoundCloud puts next to the account [id].
  Future<List<OnlineResult>> relatedTo(int id) async => [
    for (final u in await _collectionOf('/users/$id/relatedartists', 12)) ?_person(u),
  ];

  /// The same for the verified account called [name].
  Future<List<OnlineResult>> related(String name) async {
    String plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    try {
      final users = _maps(((await web.get('/search/users', {'q': name, 'limit': '10'})) as Map)['collection']);
      final own = users.where((u) => u['verified'] == true && plain('${u['username']}') == plain(name)).firstOrNull;
      return own == null ? const [] : await relatedTo((own['id'] as num).toInt());
    } catch (_) {
      return const [];
    }
  }

  /// Only SoundCloud's own search has the codes.
  @override
  Future<Track?> byIsrc(String isrc, String query, Duration? length) async {
    final found = await web.get('/search/tracks', {'q': query, 'limit': '10'});
    final songs = _maps((found as Map)['collection']);
    await _check(songs);
    for (final j in songs) {
      final t = webTrack(j);
      if (t != null && Isrcs.same(isrc, t.id, length, t.duration)) return t;
    }
    return null;
  }

  /// What the verified account called [name] says about itself.
  Future<String?> about(String name) async {
    String plain(Object? s) => '$s'.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final users = _maps(((await web.get('/search/users', {'q': name, 'limit': '10'})) as Map)['collection']);
    final text = users.where((u) => u['verified'] == true && plain(u['username']) == plain(name)).firstOrNull?['description'];
    return text is String && text.trim().isNotEmpty ? text.trim() : null;
  }

  /// How many follow the verified account of this very name; null without one.
  Future<int?> followers(String name) async {
    String plain(Object? s) => '$s'.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final users = _maps(((await web.get('/search/users', {'q': name, 'limit': '10'})) as Map)['collection']);
    for (final u in users) {
      if (u['verified'] == true && plain(u['username']) == plain(name)) return (u['followers_count'] as num?)?.toInt();
    }
    return null;
  }

  Future<OnlineResult?> artistAt(String url) async {
    final u = await web.get('/resolve', {'url': url});
    return u is Map && u['kind'] == 'user' ? _person(u.cast<String, dynamic>()) : null;
  }

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    final id = int.tryParse(artist.collectionId ?? '');
    if (id == null) return;
    var query = {'limit': '100', 'linked_partitioning': '1'};
    for (var n = 0; n < 4; n++) {
      final part = await web.get('/users/$id/tracks', query);
      if (part is! Map) return;
      final found = _maps(part['collection']);
      await _check(found);
      yield [for (final j in found) ?webTrack(j)];
      final next = Uri.tryParse('${part['next_href'] ?? ''}')?.queryParameters['offset'];
      if (next == null) return;
      query = {...query, 'offset': next};
    }
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final id = int.tryParse(artist.collectionId ?? '');
    if (id == null) return ArtistPageData(const [], const []);
    Future<List<Map<String, dynamic>>> extra(String path) => _collectionOf(path, 50).catchError((Object _) => <Map<String, dynamic>>[]);
    // All at once. Only the songs have to be there.
    final songs = _collectionOf('/users/$id/toptracks');
    final rest = (
      extra('/users/$id/albums'),
      extra('/users/$id/playlists_without_albums'),
      web.get('/users/soundcloud:users:$id/web-profiles').catchError((Object _) => null),
      relatedTo(id).catchError((Object _) => <OnlineResult>[]),
      web.get('/users/$id').catchError((Object _) => null),
    ).wait;
    final top = await songs;
    final (albums, sets, profiles, fans, account) = await rest;
    final (merch, links) = profilesOf(_maps(profiles));
    final bio = account is Map
        ? [
            [account['city'], account['country_code']].map((v) => v is String ? v.trim() : '').where((v) => v.isNotEmpty).join(', '),
            account['description'] is String ? (account['description'] as String).trim() : '',
          ].where((v) => v.isNotEmpty).join('\n\n')
        : '';
    await _check(top);
    // The shop or download page an uploader put on a song.
    final sold = top.where((t) => '${t['purchase_url']}'.startsWith('https://')).firstOrNull;
    OnlineResult? set(Map<String, dynamic> j, String type) {
      final page = j['permalink_url'];
      if (page is! String) return null;
      return OnlineResult(
        title: '${j['title']}',
        subtitle: artist.title,
        kind: ResultKind.collection,
        collectionType: type,
        artUrl: _big(j['artwork_url']),
        collectionId: page,
        pageUrl: page,
      );
    }

    return ArtistPageData(
      [for (final j in top) ?webTrack(j)],
      [for (final j in albums) ?set(j, 'album'), for (final j in sets) ?set(j, 'playlist')],
      image: artist.artUrl,
      support: sold == null ? null : (label: null, url: '${sold['purchase_url']}'),
      merch: merch,
      links: links,
      fans: fans,
      about: bio.isEmpty ? null : bio,
      followers: account is Map && account['followers_count'] is int ? account['followers_count'] as int : null,
    );
  }

  /// The shop and the other links of a profile.
  static (String?, List<({String label, String url})>) profilesOf(List<Map<String, dynamic>> profiles) {
    String? merch;
    final links = <({String label, String url})>[];
    for (final p in profiles) {
      final url = '${p['url']}';
      final uri = Uri.tryParse(url);
      if (uri == null || !(uri.isScheme('http') || uri.isScheme('https')) || !uri.host.contains('.') || uri.userInfo.isNotEmpty) continue;
      final title = '${p['title'] ?? ''}'.trim(), network = '${p['network'] ?? ''}';
      if (merch == null &&
          (RegExp(r'\b(merch|store|shop)\b', caseSensitive: false).hasMatch(title) || RegExp(r'^(store|shop|merch)\.').hasMatch(uri.host))) {
        merch = url;
        continue;
      }
      final named = network.isEmpty || network == 'personal' ? 'Website' : '${network[0].toUpperCase()}${network.substring(1)}';
      if (links.length < 8) links.add((label: title.isEmpty || title.length > 30 ? named : title, url: url));
    }
    return (merch, links);
  }

  /// What soundcloud.com's Discover page shows everyone: what's trending, and
  /// the playlists SoundCloud puts together.
  @override
  Future<List<DiscoverShelf>> discover() async {
    Object? failure;
    Future<List<Map<String, dynamic>>> read(String path, Map<String, String> query) async {
      try {
        return _maps(((await web.get(path, query)) as Map)['collection']);
      } catch (e) {
        failure = e;
        return const [];
      }
    }

    final found = await Future.wait([
      read('/charts', {'kind': 'trending', 'genre': 'soundcloud:genres:all-music', 'limit': '30'}),
      read('/mixed-selections', {'limit': '12'}),
    ]);
    final charted = [for (final e in found[0]) if (e['track'] case final Map t) t.cast<String, dynamic>()];
    await _check(charted);
    final shelves = <DiscoverShelf>[];
    final songs = [
      for (final t in charted.map(webTrack).nonNulls)
        OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: t, pageUrl: t.pageUrl),
    ];
    if (songs.isNotEmpty) shelves.add(DiscoverShelf(tr('Trending'), songs, this));
    final curated = curatedSets(found[1]);
    if (curated.isNotEmpty) shelves.add(DiscoverShelf(tr('Curated by SoundCloud'), curated, this));
    if (shelves.isEmpty && failure != null) throw failure!;
    return shelves;
  }

  /// The playlists of the "Curated by SoundCloud" row among [selections].
  @visibleForTesting
  static List<OnlineResult> curatedSets(List<Map<String, dynamic>> selections) => [
    for (final row in selections)
      if ('${row['urn']}'.startsWith('soundcloud:selections:personalised-curated'))
        for (final set in _maps((row['items'] as Map?)?['collection']))
          if ((set['title'], set['permalink_url']) case (final String title, final String page))
            OnlineResult(
              title: title,
              subtitle: '${(set['user'] as Map?)?['username'] ?? ''}',
              kind: ResultKind.collection,
              collectionType: 'playlist',
              artUrl: _big(set['artwork_url']),
              collectionId: page,
              pageUrl: page,
            ),
  ];

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final set = await web.get('/resolve', {'url': result.collectionId ?? ''});
    return set is Map ? _filled(set['tracks']) : const [];
  }

  // ---- stations ----

  Future<List<Track>> _station(String kind, Object? id) async {
    final station = await web.get('/resolve', {'url': 'https://soundcloud.com/discover/sets/$kind-stations:$id'});
    return station is Map ? _filled(station['tracks']) : const [];
  }

  /// SoundCloud's station for the artist called [name]; empty when no account
  /// of that name is verified.
  Future<List<Track>> artistStation(String name) async {
    String plain(Object? s) => '$s'.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final users = _maps(((await web.get('/search/users', {'q': name, 'limit': '10'})) as Map)['collection']);
    final u = users.where((u) => u['verified'] == true && plain(u['username']) == plain(name)).firstOrNull;
    return u == null ? const [] : _station('artist', u['id']);
  }

  /// The station of the account [id]: that of a page you are on, verified or not.
  Future<List<Track>> accountStation(String id) => _station('artist', id);

  /// SoundCloud's station for [seed]; empty when the song isn't there.
  Future<List<Track>> songStation(Track seed) async {
    var id = seed.id.startsWith('sc:') ? seed.id.substring(3) : null;
    if (id == null) {
      if (seed.artist == 'Unknown artist') return const [];
      final found = await web.get('/search/tracks', {'q': '${seed.rawArtist} ${bareTitle(seed.rawTitle)}', 'limit': '10'});
      final match = bestMatch('${seed.rawArtist} - ${seed.rawTitle}', [for (final j in _maps((found as Map)['collection'])) ?webTrack(j)]);
      id = match?.id.substring(3);
    }
    return id == null ? const [] : _station('track', id);
  }
}
