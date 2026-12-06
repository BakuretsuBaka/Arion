import 'package:flutter/material.dart';

import '../core/track.dart';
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

  // The song search and the artist search use the same yt-dlp call.
  final _searches = <String, Future<List<Map<String, dynamic>>>>{};

  Future<List<Map<String, dynamic>>> _entries(String query) {
    if (_searches.length > 8) _searches.clear();
    return _searches.putIfAbsent(query, () {
      final f = ytdlp.flatSearch('scsearch20:$query');
      f.catchError((Object _) {
        _searches.remove(query); // a failed search can be tried again
        return <Map<String, dynamic>>[];
      });
      return f;
    });
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  /// SoundCloud can't search for people through yt-dlp, so the artists are the
  /// uploaders of the matching songs whose name fits what was typed.
  @override
  Future<List<OnlineResult>> searchArtists(String query) async {
    final q = _norm(query);
    if (q.length < 2) return const [];
    final out = <OnlineResult>[];
    final seen = <String>{};
    for (final e in await _entries(query)) {
      final name = e['uploader'] as String?;
      final url = e['uploader_url'] as String?;
      if (name == null || url == null || !seen.add(url)) continue;
      final n = _norm(name);
      if (n.isEmpty || !(n.contains(q) || q.contains(n))) continue;
      out.add(OnlineResult(title: name, subtitle: 'Artist', kind: ResultKind.artist, collectionId: url, pageUrl: url));
      if (out.length >= 4) break;
    }
    return out;
  }

  /// An artist's latest songs from their SoundCloud page.
  @override
  Future<ArtistPageData> artist(OnlineResult artist) async {
    final entries = await ytdlp.flatSearch('${artist.collectionId ?? artist.pageUrl}/tracks', limit: 40);
    final tracks = <Track>[];
    for (final e in entries) {
      final page = e['url'] as String?;
      final title = e['title'] as String?;
      if (page == null || title == null || !page.contains('soundcloud.com')) continue;
      tracks.add(Track(
        id: 'sc:${e['id']}',
        title: title,
        artist: artist.title,
        album: title,
        origin: TrackOrigin.soundcloud,
        uri: 'ytdlp:$page',
        pageUrl: page,
        downloadExtension: 'm4a',
      ));
    }
    return ArtistPageData(tracks, const []);
  }

  @override
  Future<List<OnlineResult>> search(String query) async {
    final entries = await _entries(query);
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

  Track _track(Map<String, dynamic> e, String page) {
    final secs = (e['duration'] as num?)?.toDouble();
    final title = (e['title'] as String?) ?? 'Untitled';
    return Track(
      id: 'sc:${e['id']}',
      title: title,
      artist: (e['uploader'] as String?) ?? 'Unknown artist',
      album: title,
      origin: TrackOrigin.soundcloud,
      artUrl: _art(e),
      duration: secs == null ? null : Duration(milliseconds: (secs * 1000).round()),
      uri: 'ytdlp:$page',
      pageUrl: page,
      downloadExtension: 'm4a',
    );
  }

  /// A track from its soundcloud.com link.
  Future<Track> fromLink(String url) async {
    final e = await ytdlp.info(url);
    return _track(e, (e['webpage_url'] as String?) ?? url);
  }
}
