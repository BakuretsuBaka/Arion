import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/track.dart';
import '../core/upload_title.dart';
import '../l10n/tr.dart';
import 'source.dart';

/// Internet Archive audio collection (archive.org/details/audio).
class ArchiveSource extends OnlineSource {
  @override
  bool get findsSongs => false;

  @override
  String get id => 'archive';
  @override
  String get name => 'Archive';
  @override
  String get description => 'archive.org audio — free & public-domain recordings';
  @override
  IconData get icon => Icons.account_balance_rounded;

  static String _str(Object? v) => v is List ? v.join(', ') : (v?.toString() ?? '');

  /// Whether an item (its metadata or search row) is listed in archive.org's
  /// Podcasts collection, whose files are episodes rather than songs.
  static bool isPodcastItem(Map<String, dynamic> meta) => switch (meta['collection']) {
        final List<dynamic> all => all.contains('podcasts'),
        final one => one == 'podcasts',
      };

  /// Archive items are collections; songs come from expanding the top items.
  @override
  Future<List<OnlineResult>> searchAlbums(String query) => _items(query);

  @override
  Future<List<OnlineResult>> search(String query) => _items(query);

  /// Off with podcasts switched off in Settings: their items are left out.
  bool podcasts = true;

  @override
  Object? get configKey => podcasts;

  /// search() and searchAlbums() run together for the same query; share one request.
  (String, Future<List<OnlineResult>>)? _last;

  @override
  void forget() {
    _last = null;
    _podcastSearches.clear();
  }

  Future<List<OnlineResult>> _items(String query) {
    final asked = queryFor(query, podcasts ? null : false);
    if (_last case (final q, final f) when q == asked) return f;
    final f = _fetch(asked);
    _last = (asked, f);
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

  /// What archive.org is asked: audio matching [query], only from the
  /// Podcasts collection, never from it, or (null) either.
  static String queryFor(String query, bool? podcasts) => '(${_escape(query)}) AND mediatype:(audio)'
      '${switch (podcasts) { true => ' AND collection:podcasts', false => ' AND NOT collection:podcasts', null => '' }}';

  // The podcast search is shown in All and under its own chip.
  final _podcastSearches = <String, Future<List<OnlineResult>>>{};

  /// Matching items of the Podcasts collection, for podcast search results.
  Future<List<OnlineResult>> searchPodcasts(String query) {
    final cached = _podcastSearches[query];
    if (cached != null) return cached;
    if (_podcastSearches.length >= 20) _podcastSearches.remove(_podcastSearches.keys.first);
    final f = _fetch(queryFor(query, true));
    _podcastSearches[query] = f;
    f.then<void>((_) {}, onError: (_) {
      _podcastSearches.remove(query);
    });
    return f;
  }

  Future<List<OnlineResult>> _fetch(String q) async {
    final uri = Uri.https('archive.org', '/advancedsearch.php', {
      'q': q,
      'fl[]': ['identifier', 'title', 'creator', 'year', 'collection'],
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
          podcast: isPodcastItem(d),
          author: _str(d['creator']),
          subtitle: [
            if (isPodcastItem(d)) tr('Podcast'),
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

  /// What an item without any MP3 is played from, the first kind it has:
  /// other audio, else a video, of which downloads keep the sound.
  static const _otherKinds = [
    ['.flac', '.m4a', '.m4b', '.ogg', '.opus', '.wav', '.aac', '.aif', '.aiff', '.alac', '.wma'],
    ['.mp4', '.m4v'],
    // Sound or a video.
    ['.webm'],
  ];

  static String _extension(Map<String, dynamic> f) => p.extension(_str(f['name'])).toLowerCase();

  static bool isVideoFile(String name) => _otherKinds[1].contains(p.extension(name).toLowerCase());

  /// A name ending like a file this source can play.
  static bool isRecording(String name) {
    final extension = p.extension(name).toLowerCase();
    return extension == '.mp3' || _otherKinds.any((kind) => kind.contains(extension));
  }

  /// The link to copy for one of an item's songs: the item's page names them
  /// all, so this one names the file too.
  static String? shareLink(Track t) {
    if (t.origin != TrackOrigin.archive || !t.id.startsWith('archive:')) return null;
    final parts = t.id.substring('archive:'.length).split('/');
    return parts.length < 2 ? null : 'https://archive.org/details/${parts.map(Uri.encodeComponent).join('/')}';
  }

  /// In a podcast every audio file is an episode in whatever format it came,
  /// so none is passed over for another's MP3. Elsewhere a song that is there
  /// only in another format joins the MP3s, unless it is one of them again.
  static List<Map<String, dynamic>> _recordings(List<Map<String, dynamic>> files, {bool podcast = false}) {
    bool mp3(Map<String, dynamic> f) => _playable.contains(_str(f['format'])) || _extension(f) == '.mp3';
    var found = files.where((f) => mp3(f) || (podcast && _otherKinds.first.contains(_extension(f)))).toList();
    for (final kind in _otherKinds) {
      if (found.isNotEmpty) break;
      found = files.where((f) => kind.contains(_extension(f))).toList();
    }
    // One per original recording: the best MP3, else the original itself.
    int rank(Map<String, dynamic> x) {
      final i = _playable.indexOf(_str(x['format']));
      if (i >= 0) return i;
      return _str(x['source']) == 'original' ? _playable.length : _playable.length + 1;
    }

    final byOriginal = <String, Map<String, dynamic>>{};
    for (final f in found) {
      var key = _str(f['original']).isEmpty ? _str(f['name']) : _str(f['original']);
      // The same episode uploaded as .m4a and .m4b.
      if (podcast) key = p.withoutExtension(key);
      final existing = byOriginal[key];
      if (existing == null || rank(f) < rank(existing)) byOriginal[key] = f;
    }
    if (!podcast && found.any(mp3)) {
      final again = _SameSong(byOriginal.values);
      bool original(Map<String, dynamic> f) => _str(f['source']) == 'original';
      final others = files.where((f) => _otherKinds.first.contains(_extension(f)));
      for (final f in [...others.where(original), ...others.where((f) => !original(f))]) {
        final from = _str(f['original']);
        if (byOriginal.containsKey(from.isEmpty ? _str(f['name']) : from) || !again.add(f)) continue;
        byOriginal[_str(f['name'])] = f;
      }
    }
    return byOriginal.values.toList()
      ..sort((a, b) {
        final ta = int.tryParse(_str(a['track']).split('/').first);
        final tb = int.tryParse(_str(b['track']).split('/').first);
        // Numbered ones first; a mix of both has no order otherwise.
        if (ta != null && tb != null && ta != tb) return ta.compareTo(tb);
        if ((ta == null) != (tb == null)) return ta == null ? 1 : -1;
        return _str(a['name']).compareTo(_str(b['name']));
      });
  }

  Future<(Map<String, dynamic>, List<Map<String, dynamic>>)> _metadata(String id) async {
    final json = await parseJsonMap(await getText(Uri.https('archive.org', '/metadata/$id')));
    return (
      (json['metadata'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{},
      ((json['files'] as List?) ?? const []).cast<Map<String, dynamic>>(),
    );
  }

  @override
  Future<List<Track>> expand(OnlineResult result) async {
    final id = result.collectionId!;
    final (meta, files) = await _metadata(id);
    await _check(meta, result.title);
    return tracksOf(id, meta, files, fallbackTitle: result.title);
  }

  /// The item whose page [url] is; what a followed item is saved as.
  static String? itemOfPage(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host != 'archive.org') return null;
    final path = uri.pathSegments;
    return path.length == 2 && path.first == 'details' && path.last.isNotEmpty ? path.last : null;
  }

  static String pageOf(String id) => 'https://archive.org/details/$id';

  /// The item [id] as a show: what it says about itself, and its files as
  /// episodes, the newest first.
  Future<(Map<String, dynamic>, List<Track>)> show(String id) async {
    final (meta, files) = await _metadata(id);
    await _check(meta, id);
    return (meta, newestFirst(tracksOf(id, meta, files, fallbackTitle: id), files));
  }

  /// [tracks] by when their file (or the one it was made from) was uploaded,
  /// the latest first; of files uploaded together, the last in the item.
  static List<Track> newestFirst(List<Track> tracks, List<Map<String, dynamic>> files) {
    final byName = {for (final f in files) _str(f['name']): f};
    int uploaded(Track t) {
      final name = t.id.substring(t.id.indexOf('/') + 1);
      final file = byName[name];
      final original = byName[_str(file?['original'])] ?? file;
      return int.tryParse(_str(original?['mtime'])) ?? 0;
    }

    final indexed = tracks.indexed.toList()
      ..sort((a, b) {
        final byTime = uploaded(b.$2).compareTo(uploaded(a.$2));
        return byTime != 0 ? byTime : b.$1.compareTo(a.$1);
      });
    return [for (final (_, t) in indexed) t];
  }

  /// The one file [name] of the item [id], for a link straight to it.
  Future<Track?> song(String id, String name) async {
    final (meta, files) = await _metadata(id);
    await _check(meta, id);
    return tracksOf(id, meta, files, fallbackTitle: id, only: name).firstOrNull;
  }

  /// Only a lone recording of an item with no creator is split by its title.
  static Future<void> _check(Map<String, dynamic> meta, String fallbackTitle) async {
    if (_str(meta['creator']).isNotEmpty) return;
    await UploadTitle.check([_str(meta['title']).isEmpty ? fallbackTitle : _str(meta['title'])]);
  }

  static List<Track> tracksOf(
    String id,
    Map<String, dynamic> meta,
    List<Map<String, dynamic>> files, {
    required String fallbackTitle,
    String? only,
  }) {
    final itemTitle = _str(meta['title']).isEmpty ? fallbackTitle : _str(meta['title']);
    final creator = _str(meta['creator']);
    final podcast = isPodcastItem(meta);
    final recordings = _recordings(files, podcast: podcast);
    final single = recordings.length == 1;
    final picked = only == null ? recordings : files.where((f) => _str(f['name']) == only).toList();
    return [
      for (final f in picked)
        podcast ? _trackOf(id, f, itemTitle, creator, single).copyWith(podcast: true) : _trackOf(id, f, itemTitle, creator, single),
    ];
  }

  static Track _trackOf(String id, Map<String, dynamic> f, String itemTitle, String creator, bool single) {
    final name = _str(f['name']);
    final video = isVideoFile(name);
    var title = _str(f['title']);
    var artist = _str(f['artist']).isNotEmpty ? _str(f['artist']) : creator;
    // Only a file that names no title of its own is named from what is there.
    if (title.isEmpty) {
      // A lone recording is what the item is called; of several, each file.
      title = single ? itemTitle : p.basenameWithoutExtension(name);
      var named = artist.isEmpty ? null : UploadTitle.naming(title, artist);
      // "01 - Song" is a track number, not an artist.
      if (artist.isEmpty && single) {
        final split = UploadTitle.split(title);
        if (split != null && int.tryParse(split.$1) == null) named = split;
      }
      if (named != null) {
        artist = UploadTitle.spelled(named.$1);
        title = named.$2;
      }
      title = UploadTitle.clean(title);
    }
    final extension = p.extension(name).toLowerCase().replaceFirst('.', '');
    return Track(
      id: 'archive:$id/$name',
      title: title,
      artist: artist.isEmpty ? 'Unknown artist' : artist,
      album: _str(f['album']).isNotEmpty ? _str(f['album']) : (video && single ? title : itemTitle),
      origin: TrackOrigin.archive,
      artUrl: 'https://archive.org/services/img/$id',
      duration: _parseLength(_str(f['length'])),
      uri: 'https://archive.org/download/$id/${name.split('/').map(Uri.encodeComponent).join('/')}',
      pageUrl: 'https://archive.org/details/$id',
      trackNumber: int.tryParse(_str(f['track']).split('/').first),
      downloadExtension: extension.isEmpty ? 'mp3' : extension,
      albumId: id,
    );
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

/// Knows an item's songs by path, name and title: many items hold each song as
/// an MP3 and once more as a FLAC, neither said to be made from the other.
class _SameSong {
  _SameSong(Iterable<Map<String, dynamic>> files) {
    files.forEach(add);
  }

  final _paths = <String>{};
  final _lengths = <String, List<double?>>{};

  static double? _seconds(Object? length) {
    var total = 0.0;
    for (final part in ArchiveSource._str(length).split(':')) {
      final n = double.tryParse(part);
      if (n == null) return null;
      total = total * 60 + n;
    }
    return total;
  }

  /// Notes [f]; false when it is a song already noted. Of one name or title,
  /// two are told apart only by their lengths.
  bool add(Map<String, dynamic> f) {
    final path = p.withoutExtension(ArchiveSource._str(f['name'])).toLowerCase();
    final title = ArchiveSource._str(f['title']).toLowerCase();
    final length = _seconds(f['length']);
    final called = ['name ${p.basename(path)}', if (title.isNotEmpty) 'title $title'];
    bool same(double? other) => length == null || other == null || (length - other).abs() <= 2;
    if (!_paths.add(path) || called.any((name) => _lengths[name]?.any(same) ?? false)) return false;
    for (final name in called) {
      (_lengths[name] ??= []).add(length);
    }
    return true;
  }
}
