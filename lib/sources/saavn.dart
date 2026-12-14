import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/des.dart';
import '../core/request_cancellation.dart';
import '../core/track.dart';
import 'listenfree.dart';
import 'source.dart';

/// JioSaavn search through a Rhythmax API proxy ([defaultHost]); every
/// search goes through that third-party server. Settings can point it at
/// your own copy.
class SaavnSource extends OnlineSource {
  SaavnSource({
    this.quality = 320,
    String? host,
    this.fallback,
    Future<String> Function(Uri)? fetch,
  }) : host = host ?? defaultHost,
       _fetch = fetch ?? getText;

  final ListenFreeSource? Function()? fallback;
  final Future<String> Function(Uri) _fetch;

  bool get fallbackEnabled => fallback?.call() != null;

  /// 96, 160 or 320 kbps.
  int quality;

  /// Where the JioSaavn API (github.com/ODSkyler/jiosaavn-api) runs. JioSaavn
  /// filters its catalog by the caller's country, so the API is meant to be
  /// hosted in India (Vercel bom1); you can point Arion at your own copy.
  String host;
  static const defaultHost = 'https://rthmx.vercel.app';

  String get apiBase => '${host.replaceAll(RegExp(r'/+$'), '')}/api';
  static final _des = Des(utf8.encode('38346591'));

  @override
  String get id => 'saavn';
  @override
  String get name => 'Saavn';
  @override
  String get description => 'JioSaavn via $host';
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
    () => _searchSongs(query),
    (backup) => backup.search(query),
  );

  Future<List<OnlineResult>> _searchSongs(String query) async {
    final body = await _fetch(Uri.parse('$apiBase/songs?q=${Uri.encodeQueryComponent(query)}'));
    final results = ((jsonDecode(body) as Map)['results'] as List?) ?? const [];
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
    () => _searchCollections(query, 'album'),
    (backup) => backup.searchAlbums(query),
  );

  @override
  Future<List<Track>> expand(OnlineResult result) =>
      result.collectionType == 'playlist'
          ? playlist(result.collectionId!, catalogId: result.catalogId, pageUrl: result.pageUrl)
          : album(result.collectionId!, catalogId: result.catalogId, pageUrl: result.pageUrl);

  Future<Map<String, dynamic>> _get(String path) async =>
      (jsonDecode(await _fetch(Uri.parse('$apiBase/$path'))) as Map).cast<String, dynamic>();

  Future<T> _recover<T>(
    Future<T> Function() read,
    Future<T> Function(ListenFreeSource) recover, {
    required bool Function(T) usable,
    Duration deadline = const Duration(seconds: 8),
  }) async {
    if (!fallbackEnabled) return read();
    final parent = RequestCancellation.current;
    final primary = RequestCancellation();
    if (parent != null) unawaited(parent.signal.then((_) => primary.cancel()));
    T? original;
    Object? failure;
    StackTrace? trace;
    try {
      final result = await primary.run(read).timeout(deadline);
      if (usable(result)) return result;
      original = result;
    } catch (error, stack) {
      failure = error;
      trace = stack;
    } finally {
      primary.cancel();
    }
    final backup = fallback?.call();
    if (backup != null && parent?.isCancelled != true) {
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

  static Track _saavnTrack(Track track, {String? albumId}) => track.copyWith(
    id: 'saavn:${track.id.substring('listenfree:'.length)}',
    origin: TrackOrigin.saavn,
    albumId: albumId,
  );

  static OnlineResult _saavnResult(OnlineResult result) {
    final page = result.pageUrl;
    final token = page == null ? null : Uri.tryParse(page)?.pathSegments.lastOrNull;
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
    Future<List<OnlineResult>> Function() primary,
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
    () => _searchCollections(query, 'playlist'),
    (backup) => backup.searchPlaylists(query),
  );

  Future<List<OnlineResult>> _searchCollections(String query, String type) async {
    final j = await _get('${type}s?q=${Uri.encodeQueryComponent(query)}');
    return [for (final r in ((j['results'] as List?) ?? const []).cast<Map<String, dynamic>>()) _collection(r, type)];
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) => _searchWithFallback(
    () => _searchArtists(query),
    (backup) => backup.searchArtists(query),
  );

  Future<List<OnlineResult>> _searchArtists(String query) async {
    final j = await _get('artists?q=${Uri.encodeQueryComponent(query)}');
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

  @override
  Future<ArtistPageData> artist(OnlineResult artist) => _recover(
    () => _artist(artist),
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

  Future<ArtistPageData> _artist(OnlineResult artist) async {
    final j = await _get('artist?token=${Uri.encodeQueryComponent(artist.collectionId!)}');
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
      final shelves = await _recover(
        () => _discover(key.$3),
        (backup) => backup.discoverFor(key.$3),
        usable: (shelves) => shelves.isNotEmpty,
        deadline: const Duration(seconds: 12),
      );
      if (shelves.isEmpty) return saved;
      if (key == _discoverKey && RequestCancellation.current?.isCancelled != true) {
        _lastDiscover = (key, shelves);
      }
      return shelves;
    } catch (_) {
      if (saved.isNotEmpty) return saved;
      rethrow;
    }
  }

  Future<List<DiscoverShelf>> _discover(String language) async {
    final j = await _get('home?lang=${Uri.encodeQueryComponent(language)}');
    final shelves = <DiscoverShelf>[];
    // Songs the feed doesn't name an artist for; their own page does.
    final unnamed = <String, Map<String, dynamic>>{};
    for (final m in ((j['modules'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
      final items = <OnlineResult>[];
      for (final r in ((m['items'] as List?) ?? const []).cast<Map<String, dynamic>>()) {
        switch (r['type']) {
          case 'song':
            if (_song(r) case final t?) {
              if (t.artist == 'Unknown artist' && r['token'] is String) unnamed[t.id] = r;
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
    if (unnamed.isNotEmpty) {
      final found = <String, Track>{};
      await Future.wait([
        for (final r in unnamed.values.take(24))
          song(r['token'] as String, catalogId: r['id']?.toString()).timeout(const Duration(seconds: 8)).then<void>((t) {
            if (t != null && t.artist != 'Unknown artist') found[t.id] = t;
          }, onError: (Object _) {}),
      ]);
      for (final shelf in shelves) {
        for (var i = 0; i < shelf.items.length; i++) {
          final item = shelf.items[i], named = item.track == null ? null : found[item.track!.id];
          if (named == null) continue;
          shelf.items[i] = OnlineResult(
              title: item.title, subtitle: named.artist, kind: ResultKind.track, artUrl: item.artUrl, track: item.track!.copyWith(artist: named.artist), duration: item.duration);
        }
      }
    }
    return shelves;
  }

  /// One song by its token (the last part of a jiosaavn.com/song/… link).
  Future<Track?> song(String token, {String? catalogId, String? pageUrl}) => _recover(
    () async => _song(await _get('song?token=${Uri.encodeQueryComponent(token)}')),
    (backup) async {
      final track = catalogId == null
          ? await backup.songByLink(pageUrl ?? _page('song', token))
          : await backup.songById(catalogId);
      return track == null ? null : _saavnTrack(track);
    },
    usable: (track) => track != null && (catalogId == null || track.artist != 'Unknown artist'),
  );

  Future<List<Track>> playlist(String token, {String? catalogId, String? pageUrl}) => _recover(
    () => _playlist(token),
    (backup) async {
      final id = _catalogId(catalogId ?? token);
      final tracks = await backup.playlist(id ?? token, link: id == null
          ? pageUrl ?? _page('featured', token) : null);
      return tracks.map(_saavnTrack).toList();
    },
    usable: (tracks) => tracks.isNotEmpty,
  );

  Future<List<Track>> _playlist(String token) async {
    final j = await _get('playlist?token=${Uri.encodeQueryComponent(token)}');
    final songs = ((j['list'] ?? j['songs']) as List? ?? const []).cast<Map<String, dynamic>>();
    return [for (final s in songs) ?_song(s)];
  }

  Future<List<Track>> album(String token, {String? catalogId, String? pageUrl}) => _recover(
    () => _album(token),
    (backup) async {
      final id = _catalogId(catalogId ?? token);
      final tracks = await backup.album(id ?? token, link: id == null
          ? pageUrl ?? _page('album', token) : null);
      return [for (final track in tracks) _saavnTrack(track, albumId: token)];
    },
    usable: (tracks) => tracks.isNotEmpty,
  );

  Future<List<Track>> _album(String token) async {
    final j = await _get('album?token=${Uri.encodeQueryComponent(token)}');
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
