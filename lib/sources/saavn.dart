import '../core/play_counts.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/link_text.dart';
import '../l10n/tr.dart';
import '../core/des.dart';
import '../core/request_cancellation.dart';
import '../core/track.dart';
import 'api_host_pool.dart';
import 'listenfree.dart';
import 'source.dart';

/// JioSaavn through Rhythmax and compatible mirrors, or a configured server.
class SaavnSource extends OnlineSource {
  SaavnSource({
    this.quality = 320,
    String? host,
    List<String>? mirrors,
    this.fallback,
    Future<String> Function(Uri)? fetch,
    DateTime Function()? now,
  }) : host = host ?? defaultHost,
       _mirrors = mirrors == null ? null : List.of(mirrors),
       _hosts = ApiHostPool(now: now),
       _fetch = fetch ?? getText;

  final ListenFreeSource? Function()? fallback;
  final Future<String> Function(Uri) _fetch;
  final List<String>? _mirrors;
  final ApiHostPool _hosts;

  bool get fallbackEnabled => fallback?.call() != null;

  /// 96, 160 or 320 kbps.
  int quality;

  /// Where the JioSaavn API (github.com/ODSkyler/jiosaavn-api) runs. JioSaavn
  /// filters its catalog by the caller's country, so the API is meant to be
  /// hosted in India (Vercel bom1); you can point Arion at your own copy.
  String host;
  static const defaultHost = 'https://rthmx.vercel.app';
  static const defaultMirrors = [
    'https://jiosaavn-api-eight-sigma.vercel.app',
    'https://1280-nine.vercel.app',
  ];
  static const _hostTimeout = Duration(seconds: 6);
  static final requestTimeout = _hostTimeout * (defaultMirrors.length + 1) + ListenFreeSource.requestTimeout;

  static String _apiBase(String host) => '${host.replaceAll(RegExp(r'/+$'), '')}/api';
  String get apiBase => _apiBase(host);

  List<String> get _apiHosts => [
    apiBase,
    for (final mirror in _mirrors ??
        (apiBase == _apiBase(defaultHost) ? defaultMirrors : const <String>[]))
      _apiBase(mirror),
  ];
  static final _des = Des(utf8.encode('38346591'));

  @override
  Object? get configKey => (host, quality, fallbackEnabled);

  @override
  String get id => 'saavn';
  @override
  String get name => 'Saavn';
  @override
  // The built-in instances are several, so they go by the API's name; a server
  // of your own by its address.
  String get description => tr('JioSaavn via {0}', [apiBase == _apiBase(defaultHost) ? 'saavn-api' : host]);
  @override
  IconData get icon => Icons.graphic_eq_rounded;

  static String decryptMediaUrl(String encrypted) {
    final bytes = _des.decryptEcb(base64.decode(encrypted.trim()));
    return utf8.decode(bytes, allowMalformed: true).replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
  }

  static String _unescape(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&amp;', '&')
      .replaceAll('&#039;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');

  static String? _art(Object? url) {
    final u = url as String?;
    // Saavn's "no photo" placeholders (a grey camera / note) look broken; show ours instead.
    // An artist's own page sends the site's share picture, its logo, instead.
    if (u == null || u.isEmpty || u.contains('default') || u.contains('share-image')) return null;
    return u.replaceFirst(RegExp(r'\d+x\d+'), '500x500').replaceFirst('http://', 'https://');
  }

  static String _artists(Object? artists) {
    // Usually {primary: [...]}, but the home feed sends a plain list.
    final primary = (artists is List ? artists : (artists as Map?)?['primary'] as List?) ?? const [];
    final names = [for (final a in primary) _unescape('${(a as Map)['name']}')];
    Track.learnArtists(names);
    return names.join(', ');
  }

  Track? _song(Map<String, dynamic> r, {String? albumTitle, String? albumToken, int? trackNumber, int? albumYear}) {
    final id = r['id']?.toString();
    if (id == null || id.isEmpty) return null;
    final info = (r['more_info'] as Map?)?.cast<String, dynamic>() ?? const {};
    final enc = (r['encrypted_media_url'] ?? info['encrypted_media_url']) as String?;
    if (enc == null || enc.isEmpty) return null;
    String uri;
    try {
      uri = decryptMediaUrl(enc).replaceFirst(RegExp(r'_96(?=\.mp4)'), '_$quality');
    } catch (_) {
      return null;
    }
    var artists = _artists(info['artists'] ?? r['artists']);
    // The feed's subtitle is "Artist - Album", or just the title when it
    // doesn't know the artist; then there is none to read from it.
    final subtitle = _unescape('${r['subtitle'] ?? ''}');
    if (artists.isEmpty && subtitle.contains(' - ')) artists = subtitle.split(' - ').first;
    final album = _unescape('${albumTitle ?? info['album'] ?? ''}');
    final secs = int.tryParse('${info['duration'] ?? r['duration'] ?? ''}');
    PlayCounts.remember('saavn:$id', r['play_count'] ?? info['play_count']);
    return Track(
      id: 'saavn:$id',
      title: _unescape('${r['title'] ?? 'Unknown'}'),
      artist: artists.isEmpty ? 'Unknown artist' : artists,
      album: album.isEmpty ? 'Unknown album' : album,
      origin: TrackOrigin.saavn,
      artUrl: _art(r['image']),
      duration: secs == null ? null : Duration(seconds: secs),
      uri: uri,
      pageUrl: (r['perma_url'] ?? r['track_url']) as String?,
      // On an album's page, the album's year.
      year: albumYear ?? int.tryParse('${r['year'] ?? ''}'),
      trackNumber: trackNumber,
      downloadExtension: 'm4a',
      albumId: albumToken ?? (info['album_token'] ?? info['album_id'])?.toString(),
      explicit: r['isExplicit'] == true || r['explicit_content'] == '1' || info['explicit_content'] == '1',
    );
  }

  @override
  Future<List<OnlineResult>> search(String query) => _searchWithFallback(
    (base) => _searchSongs(base, query),
    (backup) => backup.search(query),
  );

  Future<List<OnlineResult>> _searchSongs(String base, String query) async {
    final j = await _get(base, 'songs?q=${Uri.encodeQueryComponent(query)}');
    final results = (j['results'] as List?) ?? const [];
    return [
      for (final r in results.cast<Map<String, dynamic>>())
        if (_song(r) case final t?)
          OnlineResult(
            title: t.title,
            subtitle: [t.artist, if (t.album != 'Unknown album') t.album].join(' • '),
            kind: ResultKind.track,
            artUrl: t.artUrl,
            duration: t.duration,
            track: t,
            pageUrl: t.pageUrl,
          ),
    ];
  }

  @override
  Future<List<OnlineResult>> searchAlbums(String query) => _searchWithFallback(
    (base) => _searchCollections(base, query, 'album'),
    (backup) => backup.searchAlbums(query),
  );

  @override
  Future<List<Track>> expand(OnlineResult result) =>
      result.collectionType == 'playlist'
          ? playlist(result.collectionId!, catalogId: result.catalogId, pageUrl: result.pageUrl)
          : album(result.collectionId!, catalogId: result.catalogId, pageUrl: result.pageUrl);

  Future<Map<String, dynamic>> _get(String base, String path) async {
    final j = jsonDecode(await _fetch(Uri.parse('$base/$path')));
    if (j is! Map || j.containsKey('error') || j['success'] == false) {
      throw const FormatException('Invalid Saavn API response');
    }
    return j.cast<String, dynamic>();
  }

  Future<T> _recover<T>(
    Future<T> Function(String base) read,
    Future<T> Function(ListenFreeSource) recover, {
    required bool Function(T) usable,
    Duration singleHostTimeout = const Duration(seconds: 8),
  }) async {
    final hosts = _apiHosts;
    if (hosts.length == 1 && !fallbackEnabled) return read(hosts.single);
    T? original;
    Object? failure;
    StackTrace? trace;
    try {
      final result = await _hosts.read(
        hosts, read, usable: usable, timeout: hosts.length == 1 ? singleHostTimeout : _hostTimeout,
      );
      if (usable(result)) return result;
      original = result;
    } catch (error, stack) {
      failure = error;
      trace = stack;
    }
    final backup = fallback?.call();
    if (backup != null && RequestCancellation.current?.isCancelled != true) {
      try {
        final result = await recover(backup);
        if (usable(result)) return result;
      } catch (_) {
        // Keep the error from the primary provider if both are unavailable.
      }
    }
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
    return original as T;
  }

  static String? _catalogId(String? id) =>
      id != null && RegExp(r'^\d+$').hasMatch(id) ? id : null;

  static String _page(String type, String token) =>
      Uri(scheme: 'https', host: 'www.jiosaavn.com', pathSegments: [type, type, token]).toString();

  static Track _saavnTrack(Track track, {String? albumId}) {
    final id = 'saavn:${track.id.substring('listenfree:'.length)}';
    PlayCounts.remember(id, PlayCounts.of(track.id));
    return track.copyWith(id: id, origin: TrackOrigin.saavn, albumId: albumId);
  }

  static OnlineResult _saavnResult(OnlineResult result) {
    final page = result.pageUrl;
    final token = page == null ? null : readableLink(page)?.pathSegments.lastOrNull;
    final track = result.track;
    return OnlineResult(
      title: result.title,
      subtitle: result.subtitle,
      kind: result.kind,
      collectionType: result.collectionType,
      artUrl: result.artUrl,
      duration: result.duration,
      track: track == null ? null : _saavnTrack(track),
      catalogId: result.collectionId,
      collectionId: result.collectionId == null ? null : token ?? result.collectionId,
      pageUrl: page,
    );
  }

  Future<List<OnlineResult>> _searchWithFallback(
    Future<List<OnlineResult>> Function(String base) primary,
    Future<List<OnlineResult>> Function(ListenFreeSource) backup,
  ) => _recover(
    primary,
    (source) async => (await backup(source)).map(_saavnResult).toList(),
    usable: (results) => results.isNotEmpty,
  );

  OnlineResult _collection(Map<String, dynamic> r, String type) {
    final info = (r['more_info'] as Map?)?.cast<String, dynamic>() ?? const {};
    final artists = _artists(info['artists'] ?? r['artists']);
    final count = '${info['song_count'] ?? r['song_count'] ?? ''}';
    return OnlineResult(
      title: _unescape('${r['title'] ?? ''}'),
      subtitle: [
        if (type == 'playlist') 'Playlist' else artists.ifEmpty(_unescape('${r['subtitle'] ?? ''}')),
        if ('${r['year'] ?? ''}'.isNotEmpty) '${r['year']}',
        if (type == 'playlist' && count.isNotEmpty && count != '0') '$count songs',
      ].where((x) => x.isNotEmpty).join(' • '),
      kind: ResultKind.collection,
      collectionType: type,
      artUrl: _art(r['image']),
      collectionId: '${r['token'] ?? r['id']}',
      catalogId: r['id']?.toString(),
      pageUrl: (r['perma_url'] ?? r['url'] ?? r['album_url']) as String?,
    );
  }

  @override
  Future<List<OnlineResult>> searchPlaylists(String query) => _searchWithFallback(
    (base) => _searchCollections(base, query, 'playlist'),
    (backup) => backup.searchPlaylists(query),
  );

  Future<List<OnlineResult>> _searchCollections(String base, String query, String type) async {
    final j = await _get(base, '${type}s?q=${Uri.encodeQueryComponent(query)}');
    return [for (final r in ((j['results'] as List?) ?? const []).cast<Map<String, dynamic>>()) _collection(r, type)];
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) => _searchWithFallback(
    (base) => _searchArtists(base, query),
    (backup) => backup.searchArtists(query),
  );

  Future<List<OnlineResult>> _searchArtists(String base, String query) async {
    final j = await _get(base, 'artists?q=${Uri.encodeQueryComponent(query)}');
    return [
      for (final r in ((j['results'] as List?) ?? const []).cast<Map<String, dynamic>>())
        OnlineResult(
          title: _unescape('${r['name'] ?? ''}'),
          subtitle: 'Artist',
          kind: ResultKind.artist,
          artUrl: _art(r['image']),
          collectionId: '${r['token']}',
          catalogId: r['id']?.toString(),
          pageUrl: r['perma_url'] as String?,
        ),
    ];
  }

  /// The artist behind a jiosaavn.com artist link: searched by the name in
  /// the address, and taken only when its address ends the same.
  Future<OnlineResult?> artistAt(String link) async {
    final segments = readableLink(link)?.pathSegments ?? const [];
    if (segments.length < 3) return null;
    final name = segments[1].replaceFirst(RegExp(r'-(songs|albums|biography)$'), '').replaceAll('-', ' ');
    final hits = await searchArtists(name);
    return hits.where((hit) => ListenFreeSource.sameSaavnPage(hit.pageUrl, link)).firstOrNull;
  }

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    yield await _recover(
      (base) async {
        final j = await _get(base, 'artist?token=${Uri.encodeQueryComponent(artist.collectionId!)}&n_song=100');
        return [for (final s in (j['topSongs'] as List? ?? const []).cast<Map<String, dynamic>>()) ?_song(s)];
      },
      // ListenFree's page already lists what it has.
      (_) async => const <Track>[],
      usable: (songs) => songs.isNotEmpty,
    );
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) => _recover(
    (base) => _artist(base, artist),
    (backup) async {
      var id = _catalogId(artist.catalogId ?? artist.collectionId);
      final link = artist.pageUrl ?? _page('artist', artist.collectionId!);
      if (id == null) {
        final matches = await backup.searchArtists(artist.title);
        id = matches.where((result) =>
          ListenFreeSource.sameSaavnPage(result.pageUrl, link)).firstOrNull?.collectionId;
      }
      if (id == null) return ArtistPageData(const [], const []);
      final page = await backup.artist(OnlineResult(
        title: artist.title, subtitle: artist.subtitle, kind: ResultKind.artist,
        collectionId: id, pageUrl: link,
      ));
      return ArtistPageData(
        [for (final track in page.topSongs) _saavnTrack(track)],
        page.collections.map(_saavnResult).toList(),
        image: page.image, subtitle: page.subtitle,
      );
    },
    usable: (page) => page.topSongs.isNotEmpty || page.collections.isNotEmpty,
  );

  Future<ArtistPageData> _artist(String base, OnlineResult artist) async {
    final j = await _get(base, 'artist?token=${Uri.encodeQueryComponent(artist.collectionId!)}');
    List<Map<String, dynamic>> list(String k) => ((j[k] as List?) ?? const []).cast<Map<String, dynamic>>();
    return ArtistPageData(
      [for (final s in list('topSongs')) ?_song(s)],
      [
        for (final r in [...list('latest_release'), ...list('topAlbums'), ...list('singles')])
          _collection(r, r['type'] == 'playlist' ? 'playlist' : 'album'),
        for (final r in [...list('dedicated_artist_playlist'), ...list('featured_artist_playlist')]) _collection(r, 'playlist'),
      ],
      image: _art(j['image']),
      subtitle: _unescape('${j['subtitle'] ?? ''}'),
    );
  }

  /// Language of the Saavn home feed.
  String language = 'english';

  ((String, int, String), List<DiscoverShelf>)? _lastDiscover;
  (String, int, String) get _discoverKey => (host, quality, language);
  @override
  List<DiscoverShelf> get cachedDiscover {
    final previous = _lastDiscover;
    if (previous == null || previous.$1 != _discoverKey) return const [];
    return identical(previous.$2.first.source, this) || fallbackEnabled
        ? previous.$2
        : const [];
  }

  @override
  Future<List<DiscoverShelf>> discover() async {
    final key = _discoverKey;
    final saved = cachedDiscover;
    try {
      final (shelves, unnamed) = await _recover(
        (base) => _discover(base, key.$3),
        (backup) async => (await backup.discoverFor(key.$3), const <String, String>{}),
        usable: (result) => result.$1.isNotEmpty,
        singleHostTimeout: const Duration(seconds: 9),
      );
      if (shelves.isEmpty) return saved;
      if (unnamed.isNotEmpty) await _nameShelfTracks(shelves, unnamed);
      if (key == _discoverKey && RequestCancellation.current?.isCancelled != true) {
        _lastDiscover = (key, shelves);
      }
      return shelves;
    } catch (_) {
      if (saved.isNotEmpty) return saved;
      rethrow;
    }
  }

  Future<(List<DiscoverShelf>, Map<String, String>)> _discover(String base, String language) async {
    final j = await _get(base, 'home?lang=${Uri.encodeQueryComponent(language)}');
    final shelves = <DiscoverShelf>[];
    // Songs the feed doesn't name an artist for; their own page does.
    final unnamed = <String, String>{};
    for (final m in ((j['modules'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      final items = <OnlineResult>[];
      for (final r in ((m['items'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
        switch (r['type']) {
          case 'song':
            if (_song(r) case final t?) {
              if (r['token'] case final String token when t.artist == 'Unknown artist') {
                unnamed[t.id] = token;
              }
              items.add(OnlineResult(
                  title: t.title, subtitle: t.artist, kind: ResultKind.track, artUrl: t.artUrl, track: t, duration: t.duration));
            }
          case 'album':
            items.add(_collection(r, 'album'));
          case 'playlist':
            items.add(_collection(r, 'playlist'));
        }
      }
      if (items.length >= 3) shelves.add(DiscoverShelf(_unescape('${m['title'] ?? ''}'), items, this));
    }
    return (shelves, unnamed);
  }

  /// Incomplete artist credits must not use up the Home feed's failover budget.
  Future<void> _nameShelfTracks(List<DiscoverShelf> shelves, Map<String, String> unnamed) async {
    final parent = RequestCancellation.current;
    final enrichment = RequestCancellation();
    if (parent != null) unawaited(parent.signal.then((_) => enrichment.cancel()));
    final found = <String, Track>{};
    try {
      await enrichment.run(() => Future.wait([
        for (final MapEntry(key: id, value: token) in unnamed.entries.take(24))
          song(token, catalogId: id.substring('saavn:'.length)).then<void>((t) {
            if (t != null && t.id == id && t.artist != 'Unknown artist' && !enrichment.isCancelled) {
              found[id] = t;
            }
          }, onError: (Object _) {}),
      ])).timeout(const Duration(seconds: 4));
    } on TimeoutException {
      // Use whichever credits already arrived.
    } finally {
      enrichment.cancel();
    }
    for (final shelf in shelves) {
      for (var i = 0; i < shelf.items.length; i++) {
        final item = shelf.items[i], named = found[item.track?.id];
        if (named == null) continue;
        shelf.items[i] = OnlineResult(
          title: item.title, subtitle: named.artist, kind: ResultKind.track,
          artUrl: item.artUrl, track: item.track!.copyWith(artist: named.artist),
          duration: item.duration,
        );
      }
    }
  }

  /// One song by its token (the last part of a jiosaavn.com/song/… link).
  Future<Track?> song(String token, {String? catalogId, String? pageUrl}) => _recover(
    (base) async => _song(await _get(base, 'song?token=${Uri.encodeQueryComponent(token)}')),
    (backup) async {
      final track = catalogId == null
          ? await backup.songByLink(pageUrl ?? _page('song', token))
          : await backup.songById(catalogId);
      return track == null ? null : _saavnTrack(track);
    },
    usable: (track) => track != null && (catalogId == null || track.artist != 'Unknown artist'),
  );

  Future<List<Track>> playlist(String token, {String? catalogId, String? pageUrl}) => _recover(
    (base) => _playlist(base, token),
    (backup) async {
      final id = _catalogId(catalogId ?? token);
      final tracks = await backup.playlist(id ?? token, link: id == null
          ? pageUrl ?? _page('featured', token) : null);
      return tracks.map(_saavnTrack).toList();
    },
    usable: (tracks) => tracks.isNotEmpty,
  );

  Future<List<Track>> _playlist(String base, String token) async {
    final j = await _get(base, 'playlist?token=${Uri.encodeQueryComponent(token)}');
    final songs = ((j['list'] ?? j['songs']) as List? ?? const []).cast<Map<String, dynamic>>();
    return [for (final s in songs) ?_song(s)];
  }

  Future<List<Track>> album(String token, {String? catalogId, String? pageUrl}) => _recover(
    (base) => _album(base, token),
    (backup) async {
      final id = _catalogId(catalogId ?? token);
      final tracks = await backup.album(id ?? token, link: id == null
          ? pageUrl ?? _page('album', token) : null);
      return [for (final track in tracks) _saavnTrack(track, albumId: token)];
    },
    usable: (tracks) => tracks.isNotEmpty,
  );

  Future<List<Track>> _album(String base, String token) async {
    final j = await _get(base, 'album?token=${Uri.encodeQueryComponent(token)}');
    final songs = ((j['songs'] ?? j['list']) as List? ?? const []).cast<Map<String, dynamic>>();
    final title = _unescape('${j['title'] ?? ''}');
    return [
      for (var i = 0; i < songs.length; i++)
        ?_song(songs[i], albumTitle: title, albumToken: token, trackNumber: i + 1, albumYear: int.tryParse('${j['year'] ?? ''}')),
    ];
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
