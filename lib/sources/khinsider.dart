import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/track.dart';
import 'resolver.dart';
import 'source.dart';

/// KHInsider game soundtracks, through the khinsider.squid.wtf mirror's API
/// (the main site sits behind a browser check). Songs carry a
/// `khinsider:<song page>` uri that is resolved to the MP3 on the file server
/// at play / download time.
class KhinsiderSource extends OnlineSource {
  static const base = 'https://khinsider.squid.wtf';
  static const scheme = 'khinsider:';

  @override
  String get id => 'khinsider';
  @override
  String get name => 'KHInsider';
  @override
  String get description => 'Game soundtracks (downloads.khinsider.com)';
  @override
  IconData get icon => Icons.sports_esports_rounded;

  Future<Map<String, dynamic>> _get(String path, Map<String, String> query) async {
    final body = await getText(Uri.parse('$base$path').replace(queryParameters: query));
    return jsonDecode(body) as Map<String, dynamic>;
  }

  /// Search returns albums only; songs are found by opening an album.
  @override
  Future<List<OnlineResult>> search(String query) async => const [];

  @override
  Future<List<OnlineResult>> searchAlbums(String query) async {
    final j = await _get('/api/search', {'q': query});
    return [
      for (final i in ((j['items'] as List?) ?? const []).take(30).cast<Map<String, dynamic>>())
        OnlineResult(
          title: '${i['title']}',
          subtitle: [i['albumType'], i['year']].where((x) => x != null && '$x'.isNotEmpty).join(' • '),
          kind: ResultKind.collection,
          artUrl: (i['icon'] as String?)?.replaceFirst('/thumbs_small/', '/thumbs/'),
          collectionId: i['url'] as String?,
          pageUrl: i['url'] as String?,
        ),
    ];
  }

  @override
  Future<List<DiscoverShelf>> discover() async {
    final body = await getText(Uri.parse('$base/api/latest-home?limit=24'));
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

  /// All songs of an album (its downloads.khinsider.com URL).
  Future<List<Track>> album(String url) async {
    final j = await _get('/api/album', {'url': url});
    final albumName = '${j['name'] ?? 'Unknown album'}';
    final artist = [j['albumArtist'], j['primaryArtist'], j['composers'], j['publisher']]
        .whereType<String>()
        .firstWhere((s) => s.trim().isNotEmpty, orElse: () => 'Unknown artist');
    final cover = j['coverUrl'] as String?;
    final year = int.tryParse('${j['year'] ?? ''}');
    return [
      for (final t in ((j['tracks'] as List?) ?? const []).cast<Map<String, dynamic>>())
        if (t['url'] case final String page)
          Track(
            id: 'khinsider:$page',
            title: '${t['title'] ?? 'Untitled'}',
            artist: artist,
            album: albumName,
            albumId: url,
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
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async =>
      result.collectionId == null ? const [] : album(result.collectionId!);

  /// The MP3 on KHInsider's file server for a `khinsider:` track.
  Future<ResolvedStream> stream(Track t) async {
    final j = await _get('/api/resolve', {'url': t.uri!.substring(scheme.length)});
    final mp3 = j['mp3'] as String? ?? j['directUrl'] as String?;
    if (mp3 == null) throw Exception('KHInsider has no file for this song');
    return ResolvedStream(mp3, {'User-Agent': userAgent});
  }
}
