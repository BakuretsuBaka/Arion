import 'dart:convert';

import '../core/track.dart';
import '../sources/source.dart';

/// Something opened or played from search results, kept under Recent searches:
/// a song, or the page of an artist, album, playlist or podcast show.
class RecentItem {
  RecentItem.song(Track this.track)
      : result = null,
        source = '';

  /// [source] is the id of the source [result] came from; empty for a show
  /// from the podcast directories.
  RecentItem.page(this.source, OnlineResult this.result) : track = null;

  final Track? track;
  final OnlineResult? result;
  final String source;

  /// The same thing again takes the old one's place.
  String get key => track != null
      ? 'song:${track!.id}'
      : '${result!.kind.name}:$source:${result!.collectionId ?? result!.pageUrl ?? result!.title}';

  String encode() {
    if (track case final t?) return jsonEncode({'song': t.toJson()});
    final r = result!;
    return jsonEncode({
      'source': source,
      'kind': r.kind.name,
      'title': r.title,
      'subtitle': r.subtitle,
      'artUrl': ?r.artUrl,
      'collectionId': ?r.collectionId,
      'catalogId': ?r.catalogId,
      'pageUrl': ?r.pageUrl,
      'type': r.collectionType,
      if (r.podcast) 'podcast': true,
      if (r.author.isNotEmpty) 'author': r.author,
    });
  }

  /// Null for what can't be read.
  static RecentItem? decode(String text) {
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      if (j['song'] case final Map<String, dynamic> song) return RecentItem.song(Track.fromJson(song));
      return RecentItem.page(
        j['source'] as String,
        OnlineResult(
          kind: ResultKind.values.byName(j['kind'] as String),
          title: j['title'] as String,
          subtitle: j['subtitle'] as String,
          artUrl: j['artUrl'] as String?,
          collectionId: j['collectionId'] as String?,
          catalogId: j['catalogId'] as String?,
          pageUrl: j['pageUrl'] as String?,
          collectionType: j['type'] as String,
          podcast: j['podcast'] == true,
          author: j['author'] as String? ?? '',
        ),
      );
    } catch (_) {
      return null;
    }
  }
}
