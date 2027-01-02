import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/featured.dart';
import '../core/track.dart';
import '../core/upload_title.dart';
import 'source.dart';

/// YouTube Music — search and album pages come from the same InnerTube API the
/// website uses; audio is resolved through yt-dlp (`ytdlp:<url>` uris).
class YouTubeMusicSource extends OnlineSource {
  YouTubeMusicSource({String api = 'https://music.youtube.com/youtubei/v1'}) : _api = api;
  final String _api;
  static const _songsFilter = 'EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D';
  static const _artistsFilter = 'EgWKAQIgAWoKEAkQAxAEEAkQBQ%3D%3D';
  static const _albumsFilter = 'EgWKAQIYAWoKEAkQAxAEEAkQBQ%3D%3D';
  // YouTube Music's own playlists, and those its users made.
  static const _featuredFilter = 'EgeKAQQoADgBagwQDhAKEAMQBBAJEAU%3D';
  static const _communityFilter = 'EgeKAQQoAEABagwQDhAKEAMQBBAJEAU%3D';

  @override
  String get id => 'youtube';
  @override
  String get name => 'YouTube Music';
  @override
  String get description => 'music.youtube.com via yt-dlp';
  @override
  IconData get icon => Icons.smart_display_rounded;

  Future<Map<String, dynamic>> _post(String endpoint, Map<String, dynamic> body, {String? visitor}) async {
    final res = await httpClient.bufferedRequest(
      'POST',
      Uri.parse('$_api/$endpoint?prettyPrint=false'),
      headers: {'Content-Type': 'application/json', 'User-Agent': userAgent, 'Origin': 'https://music.youtube.com'},
      body: jsonEncode({
        'context': {
          'client': {'clientName': 'WEB_REMIX', 'clientVersion': '1.20241127.01.00', 'hl': 'en', 'gl': 'US', 'visitorData': ?visitor},
        },
        ...body,
      }),
    );
    if (res.statusCode != 200) throw Exception('YouTube Music returned HTTP ${res.statusCode}');
    return parseJsonMap(utf8.decode(res.bodyBytes));
  }

  /// The shop of [artist]'s own YouTube channel (the one marked as theirs),
  /// for the browser; null when there is none. Asked only when you want it.
  Future<String?> shop(String artist) async {
    final res = await httpClient.bufferedRequest(
      'POST',
      Uri.parse('https://www.youtube.com/youtubei/v1/search?prettyPrint=false'),
      headers: {'Content-Type': 'application/json', 'User-Agent': userAgent},
      // The last part asks for channels only.
      body: jsonEncode({
        'context': {'client': {'clientName': 'WEB', 'clientVersion': '2.20241201.00.00', 'hl': 'en'}},
        'query': artist,
        'params': 'EgIQAg%3D%3D',
      }),
    );
    if (res.statusCode != 200) throw Exception('YouTube returned HTTP ${res.statusCode}');
    final channel = officialChannel(await parseJsonMap(utf8.decode(res.bodyBytes)), artist);
    if (channel == null) return null;
    final page = await httpClient.bufferedRequest('GET', Uri.parse('https://www.youtube.com/channel/$channel'),
        // Without the cookie, Europe gets a consent page instead.
        headers: {'User-Agent': userAgent, 'Accept-Language': 'en', 'Cookie': 'SOCS=CAI'});
    if (page.statusCode != 200) throw Exception('YouTube returned HTTP ${page.statusCode}');
    final store = storePage(utf8.decode(page.bodyBytes, allowMalformed: true));
    if (store == null) return null;
    // Their own shop, which the products there link; else YouTube's list.
    try {
      final listed = await httpClient.bufferedRequest('GET', Uri.parse(store),
          headers: {'User-Agent': userAgent, 'Accept-Language': 'en', 'Cookie': 'SOCS=CAI'});
      if (listed.statusCode != 200) return store;
      return ownShop(utf8.decode(listed.bodyBytes, allowMalformed: true)) ?? store;
    } catch (_) {
      return store;
    }
  }

  /// Sites that sell for many: their front page isn't the artist's shop.
  static final _marketplaces = RegExp(r'(^|\.)(amazon\.[a-z.]+|etsy\.com|ebay\.[a-z.]+|redbubble\.com|spreadshirt\.[a-z.]+|teespring\.com|bonfire\.com|lnk\.to|linktr\.ee)$');

  /// The front page of the site most products of a Store tab are sold on.
  static String? ownShop(String body) {
    final start = body.indexOf('var ytInitialData = ');
    final end = start < 0 ? -1 : body.indexOf(';</script>', start);
    if (end < 0) return null;
    final Object? data;
    try {
      data = jsonDecode(body.substring(start + 'var ytInitialData = '.length, end));
    } on FormatException {
      return null;
    }
    final cards = <Map<String, dynamic>>[];
    _find(data, 'verticalProductCardRenderer', cards);
    final counts = <String, int>{};
    for (final card in cards) {
      final host = _sellerIn(card);
      if (host != null) counts[host] = (counts[host] ?? 0) + 1;
    }
    if (counts.isEmpty) return null;
    final best = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
    // Most of them, or it isn't clear whose shop it is.
    if (best.value * 2 <= cards.length || _marketplaces.hasMatch(best.key)) return null;
    return 'https://${best.key}/';
  }

  static String? _sellerIn(Object? o) {
    if (o is Map || o is List) {
      for (final value in o is Map ? o.values : o as List) {
        if (_sellerIn(value) case final host?) return host;
      }
    } else if (o is String && o.startsWith('http')) {
      var uri = Uri.tryParse(o);
      // YouTube sends some links through its own "you're leaving" address.
      if (uri != null && uri.path == '/redirect') uri = Uri.tryParse(uri.queryParameters['q'] ?? '');
      final host = uri?.host.toLowerCase() ?? '';
      if (host.isNotEmpty && !RegExp(r'(^|\.)(youtube\.com|youtu\.be|ytimg\.com|ggpht\.com|gstatic\.com|google\.[a-z.]+|googleusercontent\.com|googleadservices\.com|doubleclick\.net)$').hasMatch(host)) {
        return host;
      }
    }
    return null;
  }

  static String? officialChannel(Map<String, dynamic> json, String artist) {
    String plain(Object? s) => '$s'.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final channels = <Map<String, dynamic>>[];
    _find(json, 'channelRenderer', channels);
    for (final c in channels) {
      final theirs = '${c['ownerBadges']}'.contains('BADGE_STYLE_TYPE_VERIFIED_ARTIST');
      final title = c['title'] is Map ? (c['title'] as Map)['simpleText'] : null;
      if (theirs && plain(title) == plain(artist)) return c['channelId'] as String?;
    }
    return null;
  }

  static String? storePage(String body) {
    final path = RegExp(r'"url":"(/(?:@[^"/]*|channel/[\w-]+)/store)"').firstMatch(body)?[1];
    return path == null ? null : 'https://www.youtube.com$path';
  }

  static void _find(Object? o, String key, List<Map<String, dynamic>> out) {
    if (o is Map) {
      for (final e in o.entries) {
        if (e.key == key && e.value is Map) out.add((e.value as Map).cast<String, dynamic>());
        _find(e.value, key, out);
      }
    } else if (o is List) {
      for (final v in o) {
        _find(v, key, out);
      }
    }
  }

  static List<Map<String, dynamic>> _items(Map<String, dynamic> json) {
    final out = <Map<String, dynamic>>[];
    _find(json, 'musicResponsiveListItemRenderer', out);
    return out;
  }

  static List<Map<String, dynamic>> _runs(Map<String, dynamic> item, int column) {
    final cols = item['flexColumns'] as List? ?? const [];
    if (column >= cols.length) return const [];
    final runs = cols[column]['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] as List?;
    return [for (final r in runs ?? const []) (r as Map).cast<String, dynamic>()];
  }

  static String? _pageType(Map<String, dynamic> run) => run['navigationEndpoint']?['browseEndpoint']
      ?['browseEndpointContextSupportedConfigs']?['browseEndpointContextMusicConfig']?['pageType'] as String?;

  /// The grey silhouette YouTube Music shows for an artist it has no photo
  /// of. It is no picture of them.
  static bool isStockAvatar(String url) => url.contains('/youtube/media/ytm/images/artist_avatar');

  static String? _thumb(Object? thumbnailHolder) {
    final out = <Map<String, dynamic>>[];
    _find(thumbnailHolder, 'thumbnail', out);
    for (final t in out) {
      final list = t['thumbnails'] as List?;
      if (list != null && list.isNotEmpty) {
        final url = list.last['url'] as String;
        if (isStockAvatar(url)) return null;
        return url.replaceFirst(RegExp(r'=w\d+-h\d+'), '=w544-h544');
      }
    }
    return null;
  }

  static Duration? _duration(String? s) {
    if (s == null || !RegExp(r'^\d+(:\d+)+$').hasMatch(s)) return null;
    var secs = 0;
    for (final part in s.split(':')) {
      secs = secs * 60 + int.parse(part);
    }
    return Duration(seconds: secs);
  }

  static Track track({
    required String videoId,
    required String title,
    required String artist,
    String? album,
    String? albumId,
    String? art,
    Duration? duration,
    int? trackNumber,
    int? year,
    bool explicit = false,
  }) {
    final url = 'https://music.youtube.com/watch?v=$videoId';
    return Track(
      id: 'yt:$videoId',
      title: title,
      artist: artist.isEmpty ? 'Unknown artist' : artist,
      album: album ?? title,
      albumId: albumId,
      origin: TrackOrigin.youtube,
      artUrl: art,
      duration: duration,
      trackNumber: trackNumber,
      year: year,
      uri: 'ytdlp:$url',
      pageUrl: url,
      downloadExtension: 'm4a',
      explicit: explicit,
    );
  }

  /// Whether a result row or queue entry carries YouTube Music's "E" badge.
  static bool _explicit(Map<String, dynamic> item) => [
        for (final b in item['badges'] as List? ?? const []) (b as Map)['musicInlineBadgeRenderer']?['icon']?['iconType'],
      ].contains('MUSIC_EXPLICIT_BADGE');

  /// Who performed, wrote and produced a song, as its "View song credits"
  /// says. Empty when it says nothing.
  Future<List<({String role, List<String> names})>> credits(String videoId) async =>
      parseCredits(await _post('browse', {'browseId': 'MPTC$videoId'}));

  static List<({String role, List<String> names})> parseCredits(Map<String, dynamic> json) {
    final sections = <Map<String, dynamic>>[];
    _find(json, 'dismissableDialogContentSectionRenderer', sections);
    String text(Object? o) => o is Map ? [for (final r in o['runs'] as List? ?? const []) (r as Map)['text']].join() : '';
    return [
      for (final section in sections)
        if (text(section['title']).trim() case final role when role.isNotEmpty)
          if ([for (final name in text(section['subtitle']).split('\n')) if (name.trim().isNotEmpty) name.trim()] case final names when names.isNotEmpty)
            (role: role, names: names),
    ];
  }

  /// Whether [videoId] is a video with pictures of its own, not one of the
  /// audio tracks YouTube Music makes from a release.
  Future<bool> isVideo(String videoId) async {
    final details = (await _post('player', {'videoId': videoId}))['videoDetails'];
    return details is! Map || details['musicVideoType'] != 'MUSIC_VIDEO_TYPE_ATV';
  }

  /// The videos a search for [query] turns up.
  Future<List<VideoHit>> videos(String query) async => parseVideos(await _post('search', {'query': query, 'params': _videosFilter}));

  static const _videosFilter = 'EgWKAQIQAWoKEAMQBBAJEAoQBQ%3D%3D';

  static List<VideoHit> parseVideos(Map<String, dynamic> json) {
    final out = <VideoHit>[];
    for (final item in _items(json)) {
      final videoId = item['playlistItemData']?['videoId'] as String? ??
          _runs(item, 0).firstOrNull?['navigationEndpoint']?['watchEndpoint']?['videoId'] as String?;
      if (videoId == null || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(videoId)) continue;
      final meta = _runs(item, 1);
      // The channel is the linked name; an unlinked one leads the line.
      final linked = meta.where((r) => const ['MUSIC_PAGE_TYPE_ARTIST', 'MUSIC_PAGE_TYPE_USER_CHANNEL'].contains(_pageType(r))).firstOrNull;
      final kinds = <Map<String, dynamic>>[];
      _find(item, 'watchEndpointMusicConfig', kinds);
      out.add((
        id: videoId,
        title: _runs(item, 0).map((r) => r['text']).join(),
        channel: '${(linked ?? meta.firstOrNull)?['text'] ?? ''}',
        official: kinds.any((k) => const ['MUSIC_VIDEO_TYPE_OMV', 'MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC'].contains(k['musicVideoType'])),
      ));
    }
    return out;
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    final json = await _post('search', {'query': query, 'params': _songsFilter});
    final results = <OnlineResult>[];
    for (final item in _items(json)) {
      final videoId = item['playlistItemData']?['videoId'] as String? ??
          _runs(item, 0).firstOrNull?['navigationEndpoint']?['watchEndpoint']?['videoId'] as String?;
      if (videoId == null) continue;
      final title = _runs(item, 0).map((r) => r['text']).join();
      final meta = _runs(item, 1);
      final artists = [for (final r in meta) if (_pageType(r) == 'MUSIC_PAGE_TYPE_ARTIST') r['text'] as String];
      Track.learnArtists(artists);
      final albumRun = meta.where((r) => _pageType(r) == 'MUSIC_PAGE_TYPE_ALBUM').firstOrNull;
      final duration = _duration(meta.map((r) => r['text'] as String).lastOrNull?.trim());
      final t = track(
        videoId: videoId,
        title: title,
        // Some songs list their artist without a link; fall back to the first run.
        artist: artists.isNotEmpty ? artists.join(', ') : (meta.firstOrNull?['text'] as String? ?? ''),
        album: albumRun?['text'] as String?,
        albumId: albumRun?['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?,
        art: _thumb(item['thumbnail']),
        duration: duration,
        explicit: _explicit(item),
      );
      results.add(OnlineResult(
        title: t.title,
        subtitle: t.artist,
        kind: ResultKind.track,
        artUrl: t.artUrl,
        duration: duration,
        track: t,
        pageUrl: t.pageUrl,
      ));
    }
    return results;
  }

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async {
    final json = await _post('search', {'query': query, 'params': _albumsFilter});
    return [
      for (final item in _items(json))
        if (item['navigationEndpoint']?['browseEndpoint']?['browseId'] case final String browseId)
          OnlineResult(
            title: _runs(item, 0).map((r) => r['text']).join(),
            subtitle: [
              for (final r in _runs(item, 1))
                if (_pageType(r) == 'MUSIC_PAGE_TYPE_ARTIST' || RegExp(r'^\d{4}$').hasMatch(r['text'] as String))
                  r['text'] as String,
            ].join(' • '),
            kind: ResultKind.collection,
            artUrl: _thumb(item['thumbnail']),
            collectionId: browseId,
            pageUrl: browseUrl(browseId),
          ),
    ];
  }

  @override
  Future<List<OnlineResult>> searchPlaylists(String query) async {
    final found = await Future.wait([
      for (final params in [_featuredFilter, _communityFilter]) _post('search', {'query': query, 'params': params}),
    ]);
    return [...playlistsIn(found[0]).take(6), ...playlistsIn(found[1]).take(14)];
  }

  /// The playlists among a search's rows.
  static List<OnlineResult> playlistsIn(Map<String, dynamic> json) => [
        for (final item in _items(json))
          if (item['navigationEndpoint']?['browseEndpoint']?['browseId'] case final String browseId when browseId.startsWith('VL'))
            OnlineResult(
              title: _runs(item, 0).map((r) => r['text']).join(),
              subtitle: _runs(item, 1).map((r) => r['text']).join(),
              kind: ResultKind.collection,
              collectionType: 'playlist',
              artUrl: _thumb(item['thumbnail']),
              collectionId: browseId,
              pageUrl: browseUrl(browseId),
            ),
      ];

  /// Photo of the artist called exactly [name] (ignoring case/punctuation), if YouTube Music has one.
  Future<String?> artistImage(String name) async {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final json = await _post('search', {'query': name, 'params': _artistsFilter});
    for (final item in _items(json)) {
      final title = _runs(item, 0).map((r) => r['text']).join();
      if (norm(title) == norm(name)) return _thumb(item['thumbnail']);
    }
    return null;
  }

  /// The words of a song as YouTube Music shows them (plain text, from
  /// Musixmatch), or null. The song is found by artist and title, and has to
  /// be that one: same title, and about the same length where both are known.
  Future<String?> lyricsFor(String artist, String title, {Duration? duration}) async {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final hits = await search('$artist $title');
    String? videoId;
    for (final hit in hits) {
      final t = hit.track;
      if (t == null || norm(bareTitle(t.rawTitle)) != norm(bareTitle(title)) || !norm(t.rawArtist).contains(norm(artist))) continue;
      if (duration != null && t.duration != null && (duration - t.duration!).abs() > const Duration(seconds: 7)) continue;
      videoId = Uri.tryParse(t.pageUrl ?? '')?.queryParameters['v'];
      if (videoId != null) break;
    }
    if (videoId == null) return null;
    final next = await _post('next', {'videoId': videoId, 'isAudioOnly': true});
    final tabs = <Map<String, dynamic>>[];
    _find(next, 'tabRenderer', tabs);
    final browseId = [
      for (final tab in tabs)
        if (tab['endpoint']?['browseEndpoint']?['browseId'] case final String id when id.startsWith('MPLY')) id,
    ].firstOrNull;
    if (browseId == null) return null;
    final page = await _post('browse', {'browseId': browseId});
    final shelves = <Map<String, dynamic>>[];
    _find(page, 'musicDescriptionShelfRenderer', shelves);
    for (final shelf in shelves) {
      final text = [for (final run in shelf['description']?['runs'] as List? ?? const []) '${(run as Map)['text']}'].join().trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  /// Songs YouTube Music suggests after [videoId] (its "radio"), first the song itself.
  Future<List<Track>> radio(String videoId) async {
    final json = await _post('next', {
      'videoId': videoId,
      'playlistId': 'RDAMVM$videoId',
      'isAudioOnly': true,
    });
    final panels = <Map<String, dynamic>>[];
    _find(json, 'playlistPanelVideoRenderer', panels);
    String text(Object? o) => ((o as Map?)?['runs'] as List? ?? const []).map((r) => r['text']).join();
    final out = <Track>[];
    final uploads = <String>{};
    for (final p in panels) {
      final id = p['videoId'] as String?;
      if (id == null) continue;
      if (_isUpload(p)) uploads.add('yt:$id');
      // "Artist & Artist • Album • Year": the artists can be several, so the
      // album is found by its link, not by its place.
      final byline = [for (final r in (p['longBylineText'] as Map?)?['runs'] as List? ?? const []) (r as Map).cast<String, dynamic>()];
      final bullet = byline.indexWhere((r) => '${r['text']}'.trim() == '•');
      final named = [for (final r in byline) if (_pageType(r) == 'MUSIC_PAGE_TYPE_ARTIST') '${r['text']}'];
      final artist = named.isNotEmpty
          ? named.join(', ')
          : [for (final r in byline.take(bullet < 0 ? byline.length : bullet)) if (!RegExp(r'^\s*(&|,|and)\s*$').hasMatch('${r['text']}')) '${r['text']}'].join(', ');
      final albumRun = byline.where((r) => _pageType(r) == 'MUSIC_PAGE_TYPE_ALBUM').firstOrNull;
      final thumbs = (p['thumbnail']?['thumbnails'] as List?) ?? const [];
      out.add(track(
        videoId: id,
        title: text(p['title']),
        artist: artist,
        album: albumRun?['text'] as String?,
        albumId: albumRun?['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?,
        art: thumbs.isEmpty ? null : thumbs.last['url'] as String?,
        duration: _duration(text(p['lengthText']).trim()),
        explicit: _explicit(p),
      ));
    }
    return _named(out, uploads);
  }

  /// Whether a queue entry or playlist row is someone's own upload.
  static bool _isUpload(Map<String, dynamic> item) {
    final configs = <Map<String, dynamic>>[];
    _find(item, 'watchEndpointMusicConfig', configs);
    return configs.any((c) => c['musicVideoType'] == 'MUSIC_VIDEO_TYPE_UGC');
  }

  /// Artist and song of an upload, which its title often names; else as given.
  static (String, String) _fromTitle(String title, String uploader) {
    final (artist, song) = UploadTitle.naming(title, uploader) ?? UploadTitle.split(title) ?? (uploader, title);
    return (UploadTitle.spelled(artist), song);
  }

  /// [tracks] with those in [uploads] named by their titles.
  static Future<List<Track>> _named(List<Track> tracks, Set<String> uploads) async {
    await UploadTitle.check([for (final t in tracks) if (uploads.contains(t.id)) t.rawTitle]);
    return [
      for (final t in tracks)
        if (!uploads.contains(t.id))
          t
        else
          switch (_fromTitle(t.rawTitle, t.rawArtist)) {
            (final artist, final song) => t.copyWith(
              artist: artist,
              title: UploadTitle.clean(song),
              // Without an album of its own, it goes by the song's name.
              album: t.album == t.rawTitle ? UploadTitle.clean(song) : t.album,
            ),
          },
    ];
  }

  /// One song by its video id (music.youtube.com/watch?v=…).
  Future<Track?> song(String videoId) async {
    final json = await _post('player', {'videoId': videoId});
    final d = (json['videoDetails'] as Map?)?.cast<String, dynamic>();
    if (d == null) return null;
    final thumbs = (d['thumbnail']?['thumbnails'] as List?) ?? const [];
    final secs = int.tryParse('${d['lengthSeconds'] ?? ''}');
    var title = '${d['title'] ?? 'Untitled'}';
    var artist = '${d['author'] ?? 'Unknown artist'}'.replaceFirst(RegExp(r' - Topic$'), '');
    // Someone's own upload is named after its uploader; its title often says
    // who the song is really by. Official ones come with proper names.
    final kind = d['musicVideoType'];
    final upload = kind == null || kind == 'MUSIC_VIDEO_TYPE_UGC';
    final given = (artist, title);
    if (upload) {
      await UploadTitle.check([title]);
      (artist, title) = _fromTitle(title, artist);
    }
    final song = track(
      videoId: videoId,
      title: UploadTitle.clean(title),
      artist: artist,
      art: thumbs.isEmpty ? null : thumbs.last['url'] as String?,
      duration: secs == null ? null : Duration(seconds: secs),
    );
    if (upload && (song.artist, song.title) != given) UploadTitle.renamed[song] = true;
    return song;
  }

  /// The tracks of an album (browse id `MPREb_…`).
  Future<List<Track>> album(String browseId) async {
    // An album's share link names it as a list, whose songs name the album.
    if (browseId.startsWith('VL')) {
      final listed = await playlist(browseId);
      final albums = listed.map((t) => t.albumId).toSet();
      final one = albums.length == 1 ? albums.single : null;
      return one != null && one.startsWith('MPRE') ? album(one) : listed;
    }
    final json = await _post('browse', {'browseId': browseId});
    _versions[browseId] = otherVersionsOf(json);
    if (_versions.length > 50) _versions.remove(_versions.keys.first);
    final headers = <Map<String, dynamic>>[];
    _find(json, 'musicResponsiveHeaderRenderer', headers);
    final header = headers.firstOrNull;
    String text(Object? o) => [for (final r in (o as Map?)?['runs'] as List? ?? const []) r['text']].join();
    final albumTitle = text(header?['title']);
    final albumArtist = text(header?['straplineTextOne']);
    final art = _thumb(header?['thumbnail']);
    // "Album • 2019"
    final year = int.tryParse(RegExp(r'\b(19|20)\d\d\b').firstMatch(text(header?['subtitle']))?.group(0) ?? '');
    final tracks = <Track>[];
    for (final item in _items(json)) {
      final videoId = item['playlistItemData']?['videoId'] as String?;
      if (videoId == null) continue;
      final artists = [for (final r in _runs(item, 1)) r['text'] as String].join();
      final fixed = item['fixedColumns'] as List?;
      final dur = fixed == null || fixed.isEmpty
          ? null
          : text(fixed.first['musicResponsiveListItemFixedColumnRenderer']?['text']);
      tracks.add(track(
        videoId: videoId,
        title: _runs(item, 0).map((r) => r['text']).join(),
        artist: artists.isNotEmpty ? artists : albumArtist,
        album: albumTitle.isEmpty ? null : albumTitle,
        albumId: browseId,
        art: art,
        duration: _duration(dur),
        trackNumber: tracks.length + 1,
        year: year,
        explicit: _explicit(item),
      ));
    }
    return tracks;
  }

  /// The page users know for a browse id: playlists ("VL…") as
  /// music.youtube.com/playlist?list=…, albums as their browse page.
  static String browseUrl(String id) => id.startsWith('VL')
      ? 'https://music.youtube.com/playlist?list=${id.substring(2)}'
      : 'https://music.youtube.com/browse/$id';

  /// The songs of a playlist (browse id `VL…`).
  /// It comes about a hundred at a time.
  Future<List<Track>> playlist(String browseId) async {
    var page = await _post('browse', {'browseId': browseId});
    final seenEntries = <String>{};
    final seenVideos = <String>{};
    bool newEntry(Map<String, dynamic> item, String videoId, {bool first = false}) {
      final setId = item['playlistItemData']?['playlistSetVideoId'] ??
          item['playlistItemData']?['setVideoId'];
      final unseenVideo = seenVideos.add(videoId);
      // A playlist entry id, unlike a video id, distinguishes intentional
      // repeats of the same recording from a replayed continuation.
      if (setId is String && setId.isNotEmpty) return seenEntries.add(setId);
      return first || unseenVideo;
    }
    final uploads = <String>{};
    final tracks = _tracksOf(page, include: (item, video) => newEntry(item, video, first: true), uploads: uploads);
    // Asked for as someone else, its own playlists start over instead of going on.
    final visitor = switch (page['responseContext']) { {'visitorData': final String id} => id, _ => null };
    final asked = <String>{};
    var empty = 0;
    for (var next = _nextPage(page); next != null; next = _nextPage(page)) {
      if (empty >= 3 || asked.length >= 100 || !asked.add(next)) {
        onIncomplete?.call();
        break;
      }
      try {
        page = await _more(next, visitor);
      } catch (error) {
        // The songs so far are better than none.
        debugPrint('Could not get the rest of a playlist: ${error.runtimeType}');
        onIncomplete?.call();
        break;
      }
      // An empty/overlapping page may still have a new continuation.
      final more = _tracksOf(page, include: newEntry, uploads: uploads);
      empty = more.isEmpty ? empty + 1 : 0;
      tracks.addAll(more);
    }
    return _named(tracks, uploads);
  }

  /// Only the start of a playlist could be read.
  void Function()? onIncomplete;

  /// The next page of a playlist, asked for a second time if need be.
  Future<Map<String, dynamic>> _more(String token, String? visitor) async {
    try {
      return await _post('browse', {'continuation': token}, visitor: visitor);
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      return _post('browse', {'continuation': token}, visitor: visitor);
    }
  }

  /// What to ask for the songs after [page] with, or null at the end.
  static String? _nextPage(Map<String, dynamic> page) {
    final found = <Map<String, dynamic>>[];
    _find(page, 'continuationItemRenderer', found);
    for (final item in found) {
      final commands = <Map<String, dynamic>>[];
      _find(item, 'continuationCommand', commands);
      if (commands.firstOrNull?['token'] case final String token) return token;
    }
    return null;
  }

  /// The song rows of a browse page (playlist, or an artist's top songs).
  List<Track> _tracksOf(Map<String, dynamic> json, {bool Function(Map<String, dynamic>, String)? include, Set<String>? uploads}) {
    final tracks = <Track>[];
    for (final item in _items(json)) {
      final videoId = item['playlistItemData']?['videoId'] as String?;
      if (videoId == null || include?.call(item, videoId) == false) continue;
      if (_isUpload(item)) uploads?.add('yt:$videoId');
      final albumRun = _runs(item, 2).where((r) => _pageType(r) == 'MUSIC_PAGE_TYPE_ALBUM').firstOrNull;
      final fixed = item['fixedColumns'] as List?;
      final dur = fixed == null || fixed.isEmpty
          ? null
          : [for (final r in fixed.first['musicResponsiveListItemFixedColumnRenderer']?['text']?['runs'] as List? ?? const []) r['text']]
              .join();
      tracks.add(track(
        videoId: videoId,
        title: _runs(item, 0).map((r) => r['text']).join(),
        artist: [for (final r in _runs(item, 1)) r['text'] as String].join(),
        album: albumRun?['text'] as String?,
        albumId: albumRun?['navigationEndpoint']?['browseEndpoint']?['browseId'] as String?,
        art: _thumb(item['thumbnail']),
        duration: _duration(dur),
        explicit: _explicit(item),
      ));
    }
    return tracks;
  }

  @override
  Future<List<OnlineResult>> searchArtists(String query) async {
    final json = await _post('search', {'query': query, 'params': _artistsFilter});
    return [
      for (final item in _items(json))
        if (item['navigationEndpoint']?['browseEndpoint']?['browseId'] case final String browseId when browseId.startsWith('UC'))
          OnlineResult(
            title: _runs(item, 0).map((r) => r['text']).join(),
            subtitle: 'Artist',
            kind: ResultKind.artist,
            artUrl: _thumb(item['thumbnail']),
            collectionId: browseId,
            pageUrl: 'https://music.youtube.com/channel/$browseId',
          ),
    ].take(12).toList();
  }

  /// The channel behind an @name. Asked of YouTube itself: YouTube Music only
  /// hands the address back.
  Future<String?> _channelId(String name) async {
    final res = await httpClient.bufferedRequest(
      'POST',
      Uri.parse('https://www.youtube.com/youtubei/v1/navigation/resolve_url?prettyPrint=false'),
      headers: {'Content-Type': 'application/json', 'User-Agent': userAgent, 'Origin': 'https://www.youtube.com'},
      body: jsonEncode({
        'context': {
          'client': {'clientName': 'WEB', 'clientVersion': '2.20241126.01.00', 'hl': 'en', 'gl': 'US'},
        },
        'url': Uri.https('www.youtube.com', '/$name').toString(),
      }),
    );
    if (res.statusCode != 200) return null;
    final channel = (await parseJsonMap(utf8.decode(res.bodyBytes)))['endpoint']?['browseEndpoint']?['browseId'];
    return channel is String && channel.startsWith('UC') ? channel : null;
  }

  /// The artist behind a channel link.
  Future<OnlineResult?> artistById(String id) async {
    // A link may name the channel by its @name: ask which channel that is.
    if (id.startsWith('@')) {
      final channel = await _channelId(id);
      if (channel == null) return null;
      id = channel;
    }
    final json = await _post('browse', {'browseId': id});
    final header = json['header'];
    // A channel with no music on it isn't an artist.
    if (header is! Map || (_tracksOf(json).isEmpty && _cards(json).isEmpty)) return null;
    final renderer = header.values.whereType<Map>().firstOrNull;
    final name = [for (final r in renderer?['title']?['runs'] as List? ?? const []) r['text']].join();
    return name.isEmpty ? null : OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: _thumb(header), collectionId: id);
  }

  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final json = await _post('browse', {'browseId': artist.collectionId});
    final seen = <String>{};
    return ArtistPageData(
      _tracksOf(json).where((t) => seen.add(t.id)).toList(),
      _cards(json).where((c) => seen.add('c:${c.collectionId}')).toList(),
      image: _thumb(json['header']) ?? artist.artUrl,
      audience: audienceOf(json),
      about: aboutOf(json),
    );
  }

  @override
  Stream<List<Track>> moreByArtist(OnlineResult artist, ArtistPageData page) async* {
    final json = await _post('browse', {'browseId': artist.collectionId});
    final shelves = <Map<String, dynamic>>[];
    _find(json, 'musicShelfRenderer', shelves);
    final links = <Map<String, dynamic>>[];
    if (shelves.isNotEmpty) _find(shelves.first, 'browseEndpoint', links);
    final list = links.map((e) => e['browseId']).whereType<String>().where((id) => id.startsWith('VL')).firstOrNull;
    if (list == null) return;
    var part = await _post('browse', {'browseId': list});
    final visitor = switch (part['responseContext']) { {'visitorData': final String id} => id, _ => null };
    for (var n = 0; n < 5; n++) {
      final uploads = <String>{};
      yield await _named(_tracksOf(part, uploads: uploads), uploads);
      final next = _nextPage(part);
      if (next == null) return;
      part = await _more(next, visitor);
    }
  }

  /// The description an artist's page carries.
  static String? aboutOf(Map<String, dynamic> json) {
    final shelves = <Map<String, dynamic>>[];
    _find(json, 'musicDescriptionShelfRenderer', shelves);
    for (final shelf in shelves) {
      final text = [for (final run in shelf['description']?['runs'] as List? ?? const []) '${(run as Map)['text']}'].join().trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  /// The description of the artist called [name], for a page from another source.
  Future<String?> about(String name) async {
    String plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final hit = (await searchArtists(name)).where((a) => plain(a.title) == plain(name)).firstOrNull;
    return hit == null ? null : aboutOf(await _post('browse', {'browseId': hit.collectionId}));
  }

  /// The numbers at the top of an artist's page.
  static Audience audienceOf(Map<String, dynamic> json) {
    final header = (json['header'] as Map?)?['musicImmersiveHeaderRenderer'] as Map?;
    // "163M monthly audience": the number is the first word.
    String? number(Object? text) {
      final runs = text is Map ? text['runs'] : null;
      final first = runs is List && runs.isNotEmpty && runs.first is Map ? '${(runs.first as Map)['text']}'.split(' ').first : '';
      return RegExp(r'^\d[\d.,]*[KMB]?$').hasMatch(first) ? first : null;
    }

    final button = (header?['subscriptionButton'] as Map?)?['subscribeButtonRenderer'] as Map?;
    return (monthly: number(header?['monthlyListenerCount']), subscribers: number(button?['subscriberCountText']), fans: fansOf(json));
  }

  /// The "Fans might also like" row: its cards lead to other artists.
  static List<OnlineResult> fansOf(Map<String, dynamic> json) {
    final cards = <Map<String, dynamic>>[];
    _find(json, 'musicTwoRowItemRenderer', cards);
    final seen = <String>{};
    return [
      for (final c in cards)
        if (c['navigationEndpoint']?['browseEndpoint'] case {
          'browseId': final String id,
          'browseEndpointContextSupportedConfigs': {'browseEndpointContextMusicConfig': {'pageType': 'MUSIC_PAGE_TYPE_ARTIST'}},
        } when seen.add(id))
          OnlineResult(
            title: [for (final r in c['title']?['runs'] as List? ?? const []) r['text']].join(),
            subtitle: [for (final r in c['subtitle']?['runs'] as List? ?? const []) r['text']].join(),
            kind: ResultKind.artist,
            artUrl: _thumb(c['thumbnailRenderer']),
            collectionId: id,
            pageUrl: 'https://music.youtube.com/channel/$id',
          ),
    ];
  }

  /// The numbers of the artist called [name], for a page from another source.
  Future<Audience?> audience(String name) async {
    String plain(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final hit = (await searchArtists(name)).where((a) => plain(a.title) == plain(name)).firstOrNull;
    return hit == null ? null : audienceOf(await _post('browse', {'browseId': hit.collectionId}));
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final id = result.collectionId;
    if (id == null) return const [];
    return id.startsWith('VL') ? playlist(id) : album(id);
  }

  final _versions = <String, List<OnlineResult>>{};

  /// Deluxe, remastered, clean or explicit editions of an album.
  Future<List<OnlineResult>> otherVersions(String browseId) async {
    try {
      return _versions[browseId] ?? (_versions[browseId] = otherVersionsOf(await _post('browse', {'browseId': browseId})));
    } catch (_) {
      return const [];
    }
  }

  static String _words(Object? o) => [for (final r in (o is Map ? o['runs'] as List? : null) ?? const []) r['text']].join();

  static List<OnlineResult> otherVersionsOf(Map<String, dynamic> json) {
    final carousels = <Map<String, dynamic>>[];
    _find(json, 'musicCarouselShelfRenderer', carousels);
    return [
      for (final c in carousels)
        if (_words(c['header']?['musicCarouselShelfBasicHeaderRenderer']?['title']) == 'Other versions') ..._cards(c['contents']),
    ];
  }

  /// Arion plays no videos, so shelves of them are left out.
  static bool _ofVideos(String shelf) => shelf.toLowerCase().contains('video');

  /// The charts page: its playlists, and its artists.
  static List<({String title, List<OnlineResult> items})> chartsOf(Map<String, dynamic> json) {
    final carousels = <Map<String, dynamic>>[];
    _find(json, 'musicCarouselShelfRenderer', carousels);
    final out = <({String title, List<OnlineResult> items})>[];
    for (final c in carousels) {
      var items = _cards(c['contents']);
      if (items.isEmpty) {
        final rows = <Map<String, dynamic>>[];
        _find(c['contents'], 'musicResponsiveListItemRenderer', rows);
        items = [
          for (final row in rows)
            if (row['navigationEndpoint']?['browseEndpoint']?['browseId'] case final String id when id.startsWith('UC'))
              OnlineResult(
                title: _runs(row, 0).map((r) => r['text']).join(),
                subtitle: 'Artist',
                kind: ResultKind.artist,
                artUrl: _thumb(row['thumbnail']),
                collectionId: id,
                pageUrl: 'https://music.youtube.com/channel/$id',
              ),
        ].take(20).toList();
      }
      final title = _words(c['header']?['musicCarouselShelfBasicHeaderRenderer']?['title']);
      if (items.isNotEmpty && !_ofVideos(title)) out.add((title: title, items: items));
    }
    return out;
  }

  /// The colour (ARGB) YouTube Music marks each mood and genre with, by what
  /// opens it.
  static final categoryColors = <String, int>{};

  /// "Moods & moments" and "Genres": buttons, each leading to its playlists.
  static List<({String title, List<OnlineResult> items})> moodsOf(Map<String, dynamic> json) {
    final grids = <Map<String, dynamic>>[];
    _find(json, 'gridRenderer', grids);
    final out = <({String title, List<OnlineResult> items})>[];
    for (final grid in grids) {
      final buttons = <Map<String, dynamic>>[];
      _find(grid['items'], 'musicNavigationButtonRenderer', buttons);
      for (final b in buttons) {
        if ((b['clickCommand']?['browseEndpoint']?['params'], b['solid']?['leftStripeColor']) case (final String params, final int color)) {
          categoryColors[params] = color;
        }
      }
      final items = [
        for (final b in buttons)
          if (b['clickCommand']?['browseEndpoint']?['params'] case final String params)
            OnlineResult(title: _words(b['buttonText']), subtitle: '', kind: ResultKind.collection, collectionType: 'category', collectionId: params),
      ];
      if (items.isNotEmpty) out.add((title: _words(grid['header']?['gridHeaderRenderer']?['title']), items: items));
    }
    return out;
  }

  /// The playlists of one mood or genre.
  Future<List<DiscoverShelf>> category(String params) async {
    final json = await _post('browse', {'browseId': 'FEmusic_moods_and_genres_category', 'params': params});
    final sections = <Map<String, dynamic>>[];
    _find(json, 'musicCarouselShelfRenderer', sections);
    _find(json, 'gridRenderer', sections);
    return [
      for (final s in sections)
        if (_cards(s) case final items when items.isNotEmpty)
          DiscoverShelf(
            _words(s['header']?['musicCarouselShelfBasicHeaderRenderer']?['title'] ?? s['header']?['gridHeaderRenderer']?['title']),
            items,
            this,
          ),
    ];
  }

  /// Albums / playlists from a browse page's two-row cards.
  static List<OnlineResult> _cards(Object? json) {
    final cards = <Map<String, dynamic>>[];
    _find(json, 'musicTwoRowItemRenderer', cards);
    return [
      for (final c in cards)
        if (c['navigationEndpoint']?['browseEndpoint']?['browseId'] case final String id
            when id.startsWith('MPRE') || id.startsWith('VL'))
          OnlineResult(
            title: [for (final r in c['title']?['runs'] as List? ?? const []) r['text']].join(),
            subtitle: [for (final r in c['subtitle']?['runs'] as List? ?? const []) r['text']].join(),
            kind: ResultKind.collection,
            collectionType: id.startsWith('VL') ? 'playlist' : 'album',
            artUrl: _thumb(c['thumbnailRenderer']),
            collectionId: id,
            pageUrl: browseUrl(id),
          ),
    ];
  }

  @override
  Future<List<DiscoverShelf>> discover() async {
    final shelves = <DiscoverShelf>[];
    final (releases, home) = await (
      _post('browse', {'browseId': 'FEmusic_new_releases_albums'}),
      _post('browse', {'browseId': 'FEmusic_home'}),
    ).wait;
    final newAlbums = _cards(releases).take(24).toList();
    if (newAlbums.isNotEmpty) shelves.add(DiscoverShelf('New releases', newAlbums, this));
    final carousels = <Map<String, dynamic>>[];
    _find(home, 'musicCarouselShelfRenderer', carousels);
    for (final c in carousels) {
      final title = [
        for (final r in c['header']?['musicCarouselShelfBasicHeaderRenderer']?['title']?['runs'] as List? ?? const [])
          r['text'],
      ].join();
      final items = _cards(c['contents']);
      if (items.length >= 3 && !_ofVideos(title)) shelves.add(DiscoverShelf(title, items, this));
    }
    // Extra pages: the rest of Discover does without one that fails.
    Future<List<({String title, List<OnlineResult> items})>> extra(String id, List<({String title, List<OnlineResult> items})> Function(Map<String, dynamic>) read) =>
        _post('browse', {'browseId': id}).then(read).catchError((Object _) => <({String title, List<OnlineResult> items})>[]);
    final charts = await extra('FEmusic_charts', chartsOf);
    shelves.addAll([for (final s in charts) DiscoverShelf(s.title, s.items, this)]);
    return shelves;
  }

  List<DiscoverShelf>? _categories;

  /// Those already read, to show without a wait.
  List<DiscoverShelf>? get knownCategories => _categories;

  /// Moods and genres, for the Search page; asked for once a run.
  Future<List<DiscoverShelf>> categories() => _askedCategories ??= _askCategories();

  /// Kept while it is under way too, so two askers share one request.
  Future<List<DiscoverShelf>>? _askedCategories;

  Future<List<DiscoverShelf>> _askCategories() async {
    try {
      return _categories = [
        for (final s in moodsOf(await _post('browse', {'browseId': 'FEmusic_moods_and_genres'}))) DiscoverShelf(s.title, s.items, this),
      ];
    } catch (_) {
      // Asked again next time.
      _askedCategories = null;
      rethrow;
    }
  }
}
