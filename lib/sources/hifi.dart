import '../core/isrc.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:xml/xml.dart';

import '../core/request_cancellation.dart';
import '../core/told_loudness.dart';
import '../core/track.dart';
import '../services/hls.dart';
import 'api_host_pool.dart';
import 'resolver.dart';
import 'source.dart';

class HifiSource extends OnlineSource {
  HifiSource({
    String Function()? server,
    bool Function()? preferFlac,
    Iterable<String> mirrors = publicMirrors,
    List<String> Function()? moreMirrors,
    Future<String> Function(Uri)? fetch,
    Future<String> Function(List<Uri>)? joinSegments,
  }) : _server = server ?? (() => ''),
       _preferFlac = preferFlac ?? (() => false),
       _mirrors = mirrors.toList(growable: false),
       _moreMirrors = moreMirrors ?? (() => const []),
       _fetch = fetch,
       _joinSegments = joinSegments;

  static const sourceId = 'hifi';
  static const scheme = 'hifi:';
  static const publicMirrors = [
    'https://hifi-api-eight.vercel.app',
    'https://hifi-api-bffw.onrender.com',
    'https://monochrome-api.samidy.com',
    'https://hifi-api-w9y8.onrender.com',
    'https://hifi-api-dn40.onrender.com',
    'https://hifi-api-test.vercel.app',
  ];

  static final _number = RegExp(r'^\d+$');
  static final _uuid = RegExp(
    r'^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$',
  );
  static final _requestId = RegExp(r'^[a-fA-F0-9-]{16,64}$');
  static const _pageSize = 100;

  final String Function() _server;
  final bool Function() _preferFlac;
  final List<String> _mirrors;

  /// Servers found since, asked after [_mirrors].
  final List<String> Function() _moreMirrors;
  final Future<String> Function(Uri)? _fetch;
  final Future<String> Function(List<Uri>)? _joinSegments;
  final _catalog = ApiHostPool();
  final _playback = ApiHostPool();
  HlsFlattener? _flattener;

  @override
  Object? get configKey => _server();

  @override
  String get id => sourceId;
  @override
  String get name => 'HiFi';
  @override
  String get description => 'TIDAL music via HiFi API servers';
  @override
  IconData get icon => Icons.graphic_eq_rounded;

  static Uri? serverUri(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return uri;
  }

  static bool trackId(String value) => _number.hasMatch(value);
  static bool playlistId(String value) => _uuid.hasMatch(value);
  static String page(String type, String id) =>
      'https://tidal.com/browse/$type/$id';

  Iterable<String> get _hosts sync* {
    final custom = _server().trim();
    if (serverUri(custom) != null) yield custom;
    yield* _mirrors;
    yield* _moreMirrors();
  }

  Uri _endpoint(String host, String route, [Map<String, String>? params]) {
    final base = Uri.parse(host);
    return base.replace(
      path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$route',
      queryParameters: params,
    );
  }

  Future<Map<String, dynamic>> _read(Uri uri) async {
    final fetch = _fetch;
    if (fetch != null) return parseJsonMap(await fetch(uri));
    final response = await httpClient.bufferedRequest(
      'GET',
      uri,
      headers: {'User-Agent': userAgent, 'Accept': 'application/json'},
    );
    if (response.statusCode != 200 && response.statusCode != 202) {
      throw SourceHttpException(
        uri,
        response.statusCode,
        deploymentError: response.headers['x-vercel-error'],
      );
    }
    return parseJsonMap(response.body);
  }

  Future<Map<String, dynamic>> _json(
    String host,
    String route,
    Map<String, String> params,
  ) => _read(_endpoint(host, '$route/', params));

  Future<Map<String, dynamic>> _playbackResponse(
    String host,
    String id,
    String quality,
  ) async {
    var result = await _json(host, 'track', {'id': id, 'quality': quality});
    if (result['status'] != 'pending' && result['status'] != 'processing') {
      return result;
    }
    final idFromServer = _text(result['requestId']);
    if (idFromServer == null || !_requestId.hasMatch(idFromServer)) {
      return const {};
    }
    final pollUri = _endpoint(host, 'playback/requests/$idFromServer');
    final cancellation = RequestCancellation.current;
    var finished = false;
    try {
      while (cancellation?.isCancelled != true) {
        await Future.any([
          Future<void>.delayed(const Duration(seconds: 1)),
          if (cancellation != null) cancellation.signal,
        ]);
        if (cancellation?.isCancelled == true) break;
        result = await _read(pollUri);
        if (result['status'] != 'pending' && result['status'] != 'processing') {
          finished = true;
          return result;
        }
      }
      return const {};
    } finally {
      if (!finished && _fetch == null) {
        unawaited(_cancelPending(pollUri));
      }
    }
  }

  Future<void> _cancelPending(Uri uri) async {
    try {
      // The pool cancelled the lookup's requests. Release its upstream slot separately.
      await RequestCancellation().run(
        () => httpClient.bufferedRequest(
          'DELETE',
          uri,
          headers: {'User-Agent': userAgent, 'Accept': 'application/json'},
          timeout: const Duration(seconds: 3),
        ),
      );
    } catch (_) {
      // The server also expires queued requests.
    }
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map<String, dynamic> ? value : const {};
  static List<Map<String, dynamic>> _items(Object? value) {
    final rows = value is List ? value : _map(value)['items'];
    if (rows is! List) return const [];
    return rows
        .where((row) => _map(row)['type'] != 'video')
        .map((row) => _map(_map(row)['item'] ?? row))
        .where((row) => row.isNotEmpty)
        .toList();
  }

  static Map<String, dynamic> _data(Map<String, dynamic> json) =>
      _map(json['data'] ?? json);
  static String? _text(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;
  static String _id(Object? value) =>
      value is int ? '$value' : _text(value) ?? '';
  static String? _image(Object? value) {
    final id = _text(value);
    return id != null && _uuid.hasMatch(id)
        ? 'https://resources.tidal.com/images/${id.replaceAll('-', '/')}/640x640.jpg'
        : null;
  }

  static String? _artists(Map<String, dynamic> row) {
    final names = _items(
      row['artists'],
    ).map((artist) => _text(artist['name'])).whereType<String>().toList();
    if (names.isEmpty) return _text(_map(row['artist'])['name']);
    Track.learnArtists(names);
    return names.join(', ');
  }

  static Track? _track(Map<String, dynamic> row) {
    final id = _id(row['id']);
    final title = _text(row['title']);
    if (!trackId(id) || title == null) return null;
    final album = _map(row['album']);
    final albumId = _id(album['id']);
    final seconds = row['duration'];
    final version = _text(row['version']);
    Isrcs.remember('$scheme$id', row['isrc']);
    return Track(
      id: '$scheme$id',
      origin: TrackOrigin.hifi,
      title: version == null || title.endsWith('($version)')
          ? title
          : '$title ($version)',
      artist: _artists(row) ?? 'Unknown artist',
      album: _text(album['title']) ?? 'Unknown album',
      albumId: trackId(albumId) ? albumId : null,
      artUrl: _image(album['cover']),
      duration: seconds is int && seconds >= 0
          ? Duration(seconds: seconds)
          : null,
      uri: '$scheme$id',
      pageUrl: page('track', id),
      trackNumber: row['trackNumber'] is int ? row['trackNumber'] as int : null,
      discNumber: row['volumeNumber'] is int
          ? row['volumeNumber'] as int
          : null,
      explicit: row['explicit'] == true,
    );
  }

  static OnlineResult? _result(Map<String, dynamic> row, String type) {
    if (type == 'track') {
      final t = _track(row);
      return t == null
          ? null
          : OnlineResult(
              kind: ResultKind.track,
              title: t.title,
              subtitle: t.artist,
              track: t,
              artUrl: t.artUrl,
              duration: t.duration,
              pageUrl: t.pageUrl,
            );
    }
    final id = _id(row[type == 'playlist' ? 'uuid' : 'id']);
    final title = _text(row[type == 'artist' ? 'name' : 'title']);
    if (title == null || !(type == 'playlist' ? playlistId(id) : trackId(id))) {
      return null;
    }
    return OnlineResult(
      kind: type == 'artist' ? ResultKind.artist : ResultKind.collection,
      title: title,
      subtitle: _artists(row) ?? '',
      collectionType: type,
      collectionId: id,
      catalogId: id,
      artUrl: _image(
        row['cover'] ?? row['picture'] ?? row['squareImage'] ?? row['image'],
      ),
      pageUrl: page(type, id),
    );
  }

  Future<List<OnlineResult>> _search(String query, String key, String type) {
    return _catalog.read(
      _hosts,
      (host) async {
        final data = _data(await _json(host, 'search', {key: query}));
        return _items(
          data['${type}s'] ?? data,
        ).map((row) => _result(row, type)).whereType<OnlineResult>().toList();
      },
      usable: (results) => results.isNotEmpty,
      timeout: const Duration(seconds: 4),
    );
  }

  @override
  Future<List<OnlineResult>> search(String query) =>
      _search(query, 's', 'track');
  @override
  Future<List<OnlineResult>> searchAlbums(String query) =>
      _search(query, 'al', 'album');
  @override
  Future<List<OnlineResult>> searchArtists(String query) =>
      _search(query, 'a', 'artist');
  @override
  Future<List<OnlineResult>> searchPlaylists(String query) =>
      _search(query, 'p', 'playlist');

  Future<Track?> song(String id) {
    if (!trackId(id)) return Future.value();
    return _catalog.read<Track?>(
      _hosts,
      (host) async {
        return _track(_data(await _json(host, 'info', {'id': id})));
      },
      usable: (track) => track != null,
      timeout: const Duration(seconds: 4),
    );
  }

  Future<OnlineResult?> artistById(String id) {
    if (!trackId(id)) return Future.value();
    return _catalog.read<OnlineResult?>(
      _hosts,
      (host) async {
        final row = _map(_data(await _json(host, 'artist', {'id': id}))['artist']);
        final name = _text(row['name']);
        return name == null ? null : OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: _image(row['picture']), collectionId: id);
      },
      usable: (artist) => artist != null,
      timeout: const Duration(seconds: 4),
    );
  }

  Future<List<Track>> album(String id) => _collection('album', id);
  Future<List<Track>> playlist(String id) => _collection('playlist', id);

  @override
  Future<List<Track>> expand(OnlineResult result) =>
      _collection(result.collectionType, result.collectionId ?? '');

  Future<List<Track>> _collection(String type, String id) async {
    if (!(type == 'playlist'
        ? playlistId(id)
        : type == 'album' && trackId(id))) {
      return const [];
    }
    final tracks = <Track>[];
    for (var offset = 0; ; offset += _pageSize) {
      final (pageTracks, total) = await _catalog.read(
        _hosts,
        (host) async {
          final data = _data(
            await _json(host, type, {
              'id': id,
              'limit': '$_pageSize',
              'offset': '$offset',
            }),
          );
          final header = _map(data[type] ?? data);
          return (
            _items(data).map(_track).whereType<Track>().toList(),
            header['numberOfTracks'] is int
                ? (header['numberOfTracks'] as int) +
                      (header['numberOfVideos'] is int
                          ? header['numberOfVideos'] as int
                          : 0)
                : null,
          );
        },
        usable: (page) => page.$1.isNotEmpty,
        timeout: const Duration(seconds: 4),
      );
      tracks.addAll(pageTracks);
      if (pageTracks.isEmpty ||
          offset + _pageSize >= (total ?? pageTracks.length)) {
        return tracks;
      }
    }
  }

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    final id = artist.collectionId ?? '';
    if (!trackId(id)) return;
    yield await _catalog.read(
      _hosts,
      (host) async => _items(_data(await _json(host, 'artist', {'f': id, 'skip_tracks': 'false'}))['tracks']).map(_track).whereType<Track>().toList(),
      usable: (songs) => songs.isNotEmpty,
      timeout: const Duration(seconds: 20),
    );
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final id = artist.collectionId ?? '';
    if (!trackId(id)) return ArtistPageData(const [], const []);
    return _catalog.read(
      _hosts,
      (host) async {
        final data = _data(
          await _json(host, 'artist', {'f': id, 'skip_tracks': 'true'}),
        );
        return ArtistPageData(
          _items(data['tracks']).map(_track).whereType<Track>().toList(),
          _items(data['albums'])
              .map((row) => _result(row, 'album'))
              .whereType<OnlineResult>()
              .toList(),
          image: _image(_map(data['artist'])['picture']) ?? artist.artUrl,
        );
      },
      usable: (page) => page.topSongs.isNotEmpty || page.collections.isNotEmpty,
      timeout: const Duration(seconds: 4),
    );
  }

  Future<ResolvedStream> stream(Track track) async {
    final uri = track.uri ?? '';
    final id = uri.startsWith(scheme) ? uri.substring(scheme.length) : '';
    if (!trackId(id)) throw const FormatException('Invalid HiFi track id');
    final quality = _preferFlac() ? 'HI_RES_LOSSLESS' : 'HIGH';

    final media = await _playback.read<({String extension, List<Uri> parts, bool lossless})?>(
      _hosts,
      (host) async {
        final data = _data(await _playbackResponse(host, id, quality));
        ToldLoudness.tidal(track.id, data['trackReplayGain'], data['trackPeakAmplitude']);
        return _media(data);
      },
      usable: (media) => media != null,
      // As long as JioSaavn and ListenFree give each server; a queued track is polled each second.
      timeout: const Duration(seconds: 6),
    );
    if (media == null) {
      throw StateError('No HiFi server returned a full, playable track');
    }
    if (media.parts.length == 1) {
      return ResolvedStream.withExtension(
        media.parts.single.toString(),
        media.extension,
        lossless: media.lossless,
      );
    }
    final join = _joinSegments;
    final path = join == null
        ? await (_flattener ??= HlsFlattener(
            await hlsCacheDirectory(),
            client: httpClient,
          )).joinMp4Segments(media.parts)
        : await join(media.parts);
    return ResolvedStream.withExtension(
      Uri.file(path).toString(),
      media.extension,
      lossless: media.lossless,
    );
  }

  static Uri? _audioUri(Object? value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    return uri != null &&
            uri.scheme == 'https' &&
            uri.userInfo.isEmpty &&
            (uri.host == 'audio.tidal.com' ||
                uri.host.endsWith('.audio.tidal.com'))
        ? uri
        : null;
  }

  static ({String extension, List<Uri> parts, bool lossless})? _media(
    Map<String, dynamic> data,
  ) {
    if (data['assetPresentation'] != 'FULL' || data['manifest'] is! String) {
      return null;
    }
    try {
      final text = utf8.decode(base64Decode(data['manifest'] as String));
      if (data['manifestMimeType'] == 'application/dash+xml') {
        final parts = _dash(text);
        final lossless = RegExp('codecs="(flac|alac)', caseSensitive: false).hasMatch(text);
        return parts == null ? null : (extension: 'm4a', parts: parts, lossless: lossless);
      }
      if (data['manifestMimeType'] != 'application/vnd.tidal.bts') return null;
      final manifest = _map(jsonDecode(text));
      if (manifest['encryptionType'] != 'NONE') return null;
      final urls = manifest['urls'];
      final url = urls is List
          ? urls.map(_audioUri).whereType<Uri>().firstOrNull
          : null;
      final extension = switch (manifest['mimeType']) {
        'audio/flac' => 'flac',
        'audio/mp4' || 'audio/aac' || 'audio/x-m4a' => 'm4a',
        _ => null,
      };
      if (url == null || extension == null) return null;
      return (extension: extension, parts: [url], lossless: extension == 'flac');
    } on FormatException {
      return null;
    } on XmlException {
      return null;
    }
  }

  static List<Uri>? _dash(String manifest) {
    final mpd = XmlDocument.parse(manifest).rootElement;
    if (mpd.name.local != 'MPD' ||
        mpd.findAllElements('ContentProtection').isNotEmpty) {
      return null;
    }
    final representation = mpd.findAllElements('Representation').firstOrNull;
    final template = representation?.getElement('SegmentTemplate');
    final init = _audioUri(template?.getAttribute('initialization'));
    final timeline = template?.getElement('SegmentTimeline');
    final pattern = template?.getAttribute('media');
    if (init == null ||
        timeline == null ||
        pattern == null ||
        !pattern.contains(r'$Number$')) {
      return null;
    }
    final start = int.tryParse(template?.getAttribute('startNumber') ?? '1');
    if (start == null || start < 0) return null;
    var number = start;
    final urls = <Uri>[init];
    for (final segment in timeline.findElements('S')) {
      final repeats = int.tryParse(segment.getAttribute('r') ?? '0');
      if (repeats == null || repeats < 0 || urls.length + repeats >= 10000) {
        return null;
      }
      for (var i = 0; i <= repeats; i++) {
        final url = _audioUri(pattern.replaceAll(r'$Number$', '$number'));
        if (url == null) return null;
        urls.add(url);
        number++;
      }
    }
    return urls.length > 1 ? urls : null;
  }
}
