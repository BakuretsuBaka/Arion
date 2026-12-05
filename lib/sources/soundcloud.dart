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

  @override
  Future<List<OnlineResult>> search(String query) async {
    final entries = await ytdlp.flatSearch('scsearch20:$query');
    final results = <OnlineResult>[];
    for (final e in entries) {
      final page = e['webpage_url'] as String? ?? e['url'] as String?;
      if (page == null) continue;
      final secs = (e['duration'] as num?)?.toDouble();
      // Skip 30-second previews of tracks that are only streamable with Go+.
      if (secs != null && secs > 29 && secs < 31) continue;
      final title = (e['title'] as String?) ?? 'Untitled';
      final artist = (e['uploader'] as String?) ?? 'Unknown artist';
      final t = Track(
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
      );
      results.add(OnlineResult(
        title: title,
        subtitle: artist,
        kind: ResultKind.track,
        artUrl: t.artUrl,
        duration: t.duration,
        track: t,
        pageUrl: page,
      ));
    }
    return results;
  }
}
