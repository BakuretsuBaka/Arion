import 'package:flutter/material.dart';

import '../core/track.dart';
import 'source.dart';

/// Internet Archive audio collection (archive.org/details/audio).
class ArchiveSource extends OnlineSource {
  @override
  String get id => 'archive';
  @override
  String get name => 'Archive';
  @override
  String get description => 'archive.org audio — free & public-domain recordings';
  @override
  IconData get icon => Icons.account_balance_rounded;

  static String _str(Object? v) => v is List ? v.join(', ') : (v?.toString() ?? '');

  /// Archive items are collections; songs come from expanding the top items.
  @override
  Future<List<OnlineResult>> searchAlbums(String query) => _items(query);

  @override
  Future<List<OnlineResult>> search(String query) => _items(query);

  /// search() and searchAlbums() run together for the same query; share one request.
  (String, Future<List<OnlineResult>>)? _last;

  Future<List<OnlineResult>> _items(String query) {
    if (_last case (final q, final f) when q == query) return f;
    final f = _fetch(query);
    _last = (query, f);
    f.catchError((_) {
      if (_last?.$2 == f) _last = null;
      return const <OnlineResult>[];
    });
    return f;
  }

  /// Search text is matched as words: characters with a meaning in
  /// archive.org's query language (brackets, quotes, AND/OR signs) are
  /// escaped so a title like "(I Can't Get No) Satisfaction" still works.
  static String _escape(String query) =>
      query.replaceAllMapped(RegExp(r'[+\-&|!(){}\[\]^"~*?:\\/]'), (m) => '\\${m[0]}');

  Future<List<OnlineResult>> _fetch(String query) async {
    final uri = Uri.https('archive.org', '/advancedsearch.php', {
      'q': '(${_escape(query)}) AND mediatype:(audio)',
      'fl[]': ['identifier', 'title', 'creator', 'year'],
      'rows': '50',
      'output': 'json',
      'sort[]': 'downloads desc',
    });
    final json = await parseJsonMap(await getText(uri));
    final docs = ((json['response'] as Map?)?['docs'] as List?) ?? const [];
    return [
      for (final d in docs.cast<Map<String, dynamic>>())
        OnlineResult(
          title: _str(d['title']).isEmpty ? _str(d['identifier']) : _str(d['title']),
          subtitle: [
            if (_str(d['creator']).isNotEmpty) _str(d['creator']),
            if (_str(d['year']).isNotEmpty) _str(d['year']),
          ].join(' • '),
          kind: ResultKind.collection,
          artUrl: 'https://archive.org/services/img/${d['identifier']}',
          collectionId: _str(d['identifier']),
          // An item is saved like an album, not copied into a playlist.
          collectionType: 'album',
          pageUrl: 'https://archive.org/details/${d['identifier']}',
        ),
    ];
  }

  /// The item (`archive.org/details/ITEM`) a song is a file of, from its id
  /// (`archive:ITEM/FILE`), for songs saved before they carried it.
  static String? itemOf(Track t) {
    final m = RegExp(r'^archive:([^/]+)/').firstMatch(t.id);
    return m?.group(1);
  }

  /// All songs of the item [id].
  Future<List<Track>> item(String id, [String title = '']) => expand(OnlineResult(
        title: title.isEmpty ? id : title,
        subtitle: '',
        kind: ResultKind.collection,
        collectionId: id,
        collectionType: 'album',
      ));

  static const _playable = ['VBR MP3', '320Kbps MP3', '256Kbps MP3', '128Kbps MP3', '64Kbps MP3', 'MP3'];

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final id = result.collectionId!;
    final json = await parseJsonMap(await getText(Uri.https('archive.org', '/metadata/$id')));
    final meta = (json['metadata'] as Map?)?.cast<String, dynamic>() ?? const {};
    final files = ((json['files'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final album = _str(meta['title']).isEmpty ? result.title : _str(meta['title']);
    final creator = _str(meta['creator']);

    // Prefer one MP3 per original recording, best quality first.
    final byOriginal = <String, Map<String, dynamic>>{};
    for (final f in files) {
      final format = _str(f['format']);
      final name = _str(f['name']);
      if (!_playable.contains(format) && !name.toLowerCase().endsWith('.mp3')) continue;
      final key = _str(f['original']).isEmpty ? name : _str(f['original']);
      final existing = byOriginal[key];
      int rank(Map<String, dynamic> x) {
        final i = _playable.indexOf(_str(x['format']));
        return i < 0 ? _playable.length : i;
      }

      if (existing == null || rank(f) < rank(existing)) byOriginal[key] = f;
    }
    final picked = byOriginal.values.toList()
      ..sort((a, b) {
        final ta = int.tryParse(_str(a['track']).split('/').first);
        final tb = int.tryParse(_str(b['track']).split('/').first);
        if (ta != null && tb != null) return ta.compareTo(tb);
        return _str(a['name']).compareTo(_str(b['name']));
      });

    return [
      for (final f in picked)
        Track(
          id: 'archive:$id/${f['name']}',
          title: _str(f['title']).isNotEmpty
              ? _str(f['title'])
              : _str(f['name']).split('/').last.replaceAll(RegExp(r'\.mp3$', caseSensitive: false), ''),
          artist: _str(f['artist']).isNotEmpty ? _str(f['artist']) : (creator.isEmpty ? 'Unknown artist' : creator),
          album: _str(f['album']).isNotEmpty ? _str(f['album']) : album,
          origin: TrackOrigin.archive,
          artUrl: 'https://archive.org/services/img/$id',
          duration: _parseLength(_str(f['length'])),
          uri: 'https://archive.org/download/$id/${_str(f['name']).split('/').map(Uri.encodeComponent).join('/')}',
          pageUrl: 'https://archive.org/details/$id',
          trackNumber: int.tryParse(_str(f['track']).split('/').first),
          downloadExtension: 'mp3',
          albumId: id,
        ),
    ];
  }

  static Duration? _parseLength(String s) {
    if (s.isEmpty) return null;
    if (s.contains(':')) {
      final parts = s.split(':').map((p) => double.tryParse(p) ?? 0).toList();
      var secs = 0.0;
      for (final p in parts) {
        secs = secs * 60 + p;
      }
      return Duration(milliseconds: (secs * 1000).round());
    }
    final v = double.tryParse(s);
    return v == null ? null : Duration(milliseconds: (v * 1000).round());
  }
}
