import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/genres.dart';
import '../core/track.dart';
import '../core/upload_title.dart';
import '../services/ytdlp.dart';
import 'source.dart';

/// SoundCloud — search and audio both go through yt-dlp, which knows how to
/// talk to SoundCloud's API.
class SoundCloudSource extends OnlineSource {
  SoundCloudSource(this.ytdlp);
  final YtDlp ytdlp;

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
    final entries = await ytdlp.flatSearch('scsearch20:$query');
    await _check(entries);
    final results = <OnlineResult>[];
    for (final e in entries) {
      final page = e['webpage_url'] as String? ?? e['url'] as String?;
      if (page == null) continue;
      final secs = (e['duration'] as num?)?.toDouble();
      // Skip 30-second previews of tracks that are only streamable with Go+.
      if (secs != null && secs > 29 && secs < 31) continue;
      final t = _track(e, page);
      results.add(OnlineResult(
        title: t.title,
        subtitle: t.artist,
        kind: ResultKind.track,
        artUrl: t.artUrl,
        duration: t.duration,
        track: t,
        pageUrl: page,
      ));
    }
    return results;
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
}
