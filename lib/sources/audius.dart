import '../l10n/tr.dart';
import '../core/song_tags.dart';
import '../core/play_counts.dart';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/genres.dart';
import '../core/track.dart';
import '../core/upload_title.dart';
import 'source.dart';

/// Audius, through its open API: search and full songs without an account.
class AudiusSource extends OnlineSource {
  static const _api = 'https://api.audius.co/v1';

  @override
  String get id => 'audius';
  @override
  String get name => 'Audius';
  @override
  String get description => 'Independent music on audius.co';
  @override
  IconData get icon => Icons.graphic_eq_rounded;

  static final _safeId = RegExp(r'^[A-Za-z0-9]+$');

  Future<Object?> _data(String path, Map<String, String> query) async {
    final uri = Uri.parse('$_api$path').replace(queryParameters: query.isEmpty ? null : query);
    final res = await httpClient.bufferedRequest('GET', uri, headers: {'User-Agent': userAgent});
    if (res.statusCode != 200) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
    final j = await parseJsonMap(utf8.decode(res.bodyBytes));
    return j['data'];
  }

  Future<List<Map<String, dynamic>>> _get(String path, [Map<String, String> query = const {}]) async =>
      (await _data(path, query) as List? ?? const []).cast<Map<String, dynamic>>();

  static String? _art(Object? sizes) => sizes is Map ? sizes['480x480'] as String? : null;

  /// A song, or null for one that is paid, followers-only or taken down.
  static Track? track(Map<String, dynamic> j, {String? album, String? albumId}) {
    final id = '${j['id']}';
    if (!_safeId.hasMatch(id) || j['is_stream_gated'] == true || j['is_streamable'] == false || j['is_delete'] == true) {
      return null;
    }
    final seconds = j['duration'] as num?;
    // Audius has no artist field of its own, only the account.
    final (artist, title) = UploadTitle.of('${j['title']}', account: (j['user'] as Map?)?['name']?.toString());
    final released = DateTime.tryParse('${j['release_date']}');
    final permalink = j['permalink'] as String?;
    PlayCounts.remember('audius:$id', j['play_count']);
    SongTags.remember('audius:$id', [j['genre'], j['mood'], j['tags']]);
    return Track(
      id: 'audius:$id',
      title: title,
      artist: artist,
      album: album ?? title,
      origin: TrackOrigin.audius,
      artUrl: _art(j['artwork']),
      duration: seconds == null ? null : Duration(seconds: seconds.round()),
      uri: '$_api/tracks/$id/stream',
      pageUrl: permalink == null ? null : 'https://audius.co$permalink',
      year: released?.year,
      genres: cleanGenres([j['genre'] as String?]),
      albumId: albumId,
      downloadExtension: 'mp3',
    );
  }

  static Future<void> _check(Iterable<Map<String, dynamic>> songs) => UploadTitle.check([for (final j in songs) '${j['title']}']);

  static List<OnlineResult> _songs(List<Map<String, dynamic>> list) => [
    for (final t in list.map(track).nonNulls)
      OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, artUrl: t.artUrl, duration: t.duration, track: t, pageUrl: t.pageUrl),
  ];

  static OnlineResult _collection(Map<String, dynamic> j) => OnlineResult(
    title: '${j['playlist_name']}',
    subtitle: '${(j['user'] as Map?)?['name'] ?? ''}',
    kind: ResultKind.collection,
    collectionType: j['is_album'] == true ? 'album' : 'playlist',
    artUrl: _art(j['artwork']),
    collectionId: '${j['id']}',
    pageUrl: j['permalink'] == null ? null : 'https://audius.co${j['permalink']}',
  );

  /// What audius.co's front page lists: what's trending, what's rising and the
  /// playlists people play.
  @override
  Future<List<DiscoverShelf>> discover() async {
    Object? failure;
    Future<List<Map<String, dynamic>>> read(String path) async {
      try {
        return await _get(path);
      } catch (e) {
        failure = e;
        return const [];
      }
    }

    final found = await Future.wait([read('/tracks/trending'), read('/tracks/trending/underground'), read('/playlists/trending')]);
    final top = [for (final list in found.take(2)) list.take(40).toList()];
    await _check([...top[0], ...top[1]]);
    final shelves = [
      for (final (title, items) in [
        (tr('Trending'), _songs(top[0])),
        (tr('Underground trending'), _songs(top[1])),
        (tr('Playlists'), [for (final j in found[2].take(24)) _collection(j)]),
      ])
        if (items.isNotEmpty) DiscoverShelf(title, items, this),
    ];
    if (shelves.isEmpty && failure != null) throw failure!;
    return shelves;
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    final found = await _get('/tracks/search', {'query': query});
    await _check(found);
    return _songs(found);
  }

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async {
    // The playlist search never returns albums; the combined one does.
    final data = await _data('/search/full', {'query': query, 'kind': 'albums', 'limit': '20'});
    return [for (final j in ((data as Map?)?['albums'] as List? ?? const []).cast<Map<String, dynamic>>()) _collection({...j, 'is_album': true})];
  }

  @override
  Future<List<OnlineResult>> searchPlaylists(String query) async => [
    for (final j in await _get('/playlists/search', {'query': query}))
      if (j['is_album'] != true) _collection(j),
  ];

  @override
  Future<List<OnlineResult>> searchArtists(String query) async => [
    for (final j in (await _get('/users/search', {'query': query})).take(10))
      if ((j['track_count'] as num? ?? 0) > 0) ?_person(j),
  ];

  static OnlineResult? _person(Map<String, dynamic> j) {
    final id = '${j['id']}', name = j['name'];
    if (!_safeId.hasMatch(id) || name is! String || name.isEmpty) return null;
    return OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: _art(j['profile_picture']), collectionId: id);
  }

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    final id = artist.collectionId ?? '';
    if (!_safeId.hasMatch(id)) return;
    for (var offset = 0; offset < 200; offset += 100) {
      final found = await _get('/users/$id/tracks', {'sort': 'plays', 'limit': '100', 'offset': '$offset'});
      await _check(found);
      yield found.map(track).nonNulls.toList();
      if (found.length < 100) return;
    }
  }

  /// How many follow [name] here; only a verified account of exactly that
  /// name counts. Null when there is none or it can't be asked.
  Future<int?> followers(String name) async {
    String plain(Object? s) => '$s'.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    for (final u in await _get('/users/search', {'query': name})) {
      if (u['is_verified'] == true && plain(u['name']) == plain(name)) return (u['follower_count'] as num?)?.toInt();
    }
    return null;
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final id = artist.collectionId ?? '';
    if (!_safeId.hasMatch(id)) return ArtistPageData(const [], const []);
    // All at once. The page does without the albums and links if they can't
    // be had.
    final top = _get('/users/$id/tracks', {'sort': 'plays', 'limit': '20'});
    final rest = (
      _get('/users/$id/albums').then<(List<Map<String, dynamic>>, Object?)>((v) => (v, null), onError: (Object e) => (const <Map<String, dynamic>>[], e)),
      _data('/users/$id', const {}).catchError((Object _) => null),
      _get('/users/$id/related', {'limit': '12'}).catchError((Object _) => <Map<String, dynamic>>[]),
    ).wait;
    final songs = await top;
    final (albums, profile, related) = await rest;
    if (songs.isEmpty && albums.$2 != null) throw albums.$2!;
    await _check(songs);
    final bio = profile is Map ? [profile['location'], profile['bio']].map((v) => v is String ? v.trim() : '').where((v) => v.isNotEmpty).join('\n\n') : '';
    return ArtistPageData(
      fans: related.map(_person).nonNulls.toList(),
      about: bio.isEmpty ? null : bio,
      followers: profile is Map && profile['follower_count'] is int ? profile['follower_count'] as int : null,
      links: profile is Map ? linksOf(profile.cast<String, dynamic>()) : const [],
      songs.map(track).nonNulls.toList(),
      [for (final j in albums.$1) _collection({...j, 'is_album': true})],
      image: artist.artUrl,
    );
  }

  /// The website and profiles a user filled in. Anyone can type anything
  /// there, so only web addresses and plain account names are taken.
  static List<({String label, String url})> linksOf(Map<String, dynamic> user) {
    String? handle(String key) {
      final name = '${user[key] ?? ''}'.trim().replaceFirst(RegExp('^@'), '');
      return RegExp(r'^[A-Za-z0-9._]+$').hasMatch(name) ? name : null;
    }

    var site = '${user['website'] ?? ''}'.trim();
    if (site.isNotEmpty && !site.contains('://')) site = 'https://$site';
    final uri = Uri.tryParse(site);
    final web = uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.contains('.') && uri.userInfo.isEmpty && !site.contains(' ');
    return [
      if (web) (label: 'Website', url: site),
      if (handle('instagram_handle') case final name?) (label: 'Instagram', url: 'https://www.instagram.com/$name'),
      if (handle('tiktok_handle') case final name?) (label: 'TikTok', url: 'https://www.tiktok.com/@$name'),
      if (handle('twitter_handle') case final name?) (label: 'X', url: 'https://x.com/$name'),
    ];
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final id = result.collectionId ?? '';
    if (!_safeId.hasMatch(id)) return const [];
    final isAlbum = result.collectionType == 'album';
    final songs = await _get('/playlists/$id/tracks');
    await _check(songs);
    return [
      for (final j in songs)
        ?track(j, album: isAlbum ? result.title : null, albumId: isAlbum ? id : null)?.copyWith(albumUrl: isAlbum ? result.pageUrl : null),
    ];
  }

  /// What an audius.co address points at.
  Future<Map<String, dynamic>?> _resolve(String page) async {
    final data = await _data('/resolve', {'url': page});
    final one = data is List ? data.firstOrNull : data;
    return one is Map ? one.cast<String, dynamic>() : null;
  }

  Future<Track?> songAt(String page) async {
    final j = await _resolve(page);
    if (j == null || j['title'] == null) return null;
    await _check([j]);
    return track(j);
  }

  Future<OnlineResult?> artistAt(String page) async {
    final j = await _resolve(page);
    if (j == null || j['handle'] == null) return null;
    return OnlineResult(title: '${j['name']}', subtitle: 'Artist', kind: ResultKind.artist, artUrl: _art(j['profile_picture']), collectionId: '${j['id']}', pageUrl: page);
  }

  /// The name and songs of the album or playlist at [page].
  Future<(String, List<Track>)?> collectionAt(String page) async {
    final j = await _resolve(page);
    if (j == null || j['playlist_name'] == null) return null;
    final found = _collection(j);
    return (found.title, await expand(found));
  }

  Future<List<Track>> album(String id, String title, {String? pageUrl}) => expand(OnlineResult(title: title, subtitle: '', kind: ResultKind.collection, collectionType: 'album', collectionId: id, pageUrl: pageUrl));
}
