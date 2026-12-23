import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/request_cancellation.dart';
import '../core/track.dart';
import '../sources/source.dart';
import 'artwork_cache.dart';
import 'square_cover.dart';
import 'track_metadata.dart';

typedef CoverFile = ({String path, Track? download});
typedef CoverBackfillProgress = ({
  int checked,
  int total,
  int added,
  int failed,
});

/// Local file lookup accepts only an unambiguous recording on the tagged
/// release. Keep version suffixes, punctuation and all credited artists.
class CoverCatalog {
  CoverCatalog({Future<http.Response> Function(Uri)? request})
    : _request = request ?? _search;

  final Future<http.Response> Function(Uri) _request;
  final _results = <CoverTags, Uri?>{};

  static Future<http.Response> _search(Uri uri) => httpClient.bufferedRequest(
    'GET',
    uri,
    timeout: const Duration(seconds: 8),
  );

  static String _key(String? value) =>
      (value ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static bool _usable(String? value) {
    final text = _key(value);
    return text.isNotEmpty &&
        !const {
          'unknown',
          'untitled',
          'unknown artist',
          'unknown album',
          'unknown title',
          'various artists',
          'track',
          'n/a',
        }.contains(text);
  }

  Future<Uri?> lookup(CoverTags tags) async {
    if (!_usable(tags.title) ||
        !_usable(tags.artist) ||
        !_usable(tags.album) ||
        (tags.duration ?? Duration.zero) <= Duration.zero) {
      return null;
    }
    if (_results.containsKey(tags)) return _results[tags];
    final response = await _request(
      Uri.https('itunes.apple.com', '/search', {
        'term': '${tags.artist} ${tags.title}',
        'entity': 'song',
        'limit': '50',
      }),
    );
    if (response.statusCode != 200) {
      throw HttpException(
        'Artwork catalog returned HTTP ${response.statusCode}',
      );
    }
    final results = jsonDecode(response.body)['results'];
    if (results is! List) return null;
    if (_results.length >= 256) _results.remove(_results.keys.first);
    return _results[tags] = _exactArtwork(tags, results);
  }

  static Uri? _exactArtwork(CoverTags tags, List<dynamic> results) {
    (int, int, Uri)? match;
    for (final item in results.whereType<Map>()) {
      if (item['kind'] != 'song' ||
          item['trackName'] is! String ||
          item['artistName'] is! String ||
          item['collectionName'] is! String ||
          _key(item['trackName'] as String) != _key(tags.title) ||
          _key(item['artistName'] as String) != _key(tags.artist) ||
          _key(item['collectionName'] as String) != _key(tags.album)) {
        continue;
      }

      final duration = item['trackTimeMillis'];
      if (duration is! int) return null;
      if ((duration - tags.duration!.inMilliseconds).abs() > 1000) continue;
      if ((tags.trackNumber ?? 0) > 0) {
        if (item['trackNumber'] is! int) return null;
        if (tags.trackNumber != item['trackNumber']) continue;
      }
      if ((tags.discNumber ?? 0) > 0) {
        if (item['discNumber'] is! int) return null;
        if (tags.discNumber != item['discNumber']) continue;
      }

      final trackId = item['trackId'];
      final collectionId = item['collectionId'];
      final raw = item['artworkUrl100'];
      if (trackId is! int || collectionId is! int || raw is! String) {
        return null;
      }
      final url = Uri.tryParse(raw.replaceFirst('100x100bb', '600x600bb'));
      if (url == null ||
          url.scheme != 'https' ||
          url.userInfo.isNotEmpty ||
          !url.host.endsWith('.mzstatic.com')) {
        return null;
      }
      final candidate = (trackId, collectionId, url);
      if (match != null && match != candidate) return null;
      match = candidate;
    }
    return match?.$3;
  }
}

enum CoverBackfillOutcome { added, skipped, deferred, failed }

/// Processes one file at a time and rechecks the on-disk tags before writing.
class CoverBackfill {
  CoverBackfill(this.artwork, {CoverCatalog? catalog})
    : _catalog = catalog ?? CoverCatalog();

  final ArtworkCache artwork;
  final CoverCatalog _catalog;
  final _cancellation = RequestCancellation();

  void cancel() => _cancellation.cancel();

  Future<CoverBackfillProgress> run(
    Iterable<CoverFile> files, {
    void Function(CoverBackfillProgress)? onProgress,
  }) async {
    final unique = <String, Track?>{};
    for (final file in files) {
      final path = p.normalize(p.absolute(file.path));
      if (!unique.containsKey(path) || file.download != null) {
        unique[path] = file.download;
      }
    }
    var checked = 0, added = 0, failed = 0;
    CoverBackfillProgress progress() =>
        (checked: checked, total: unique.length, added: added, failed: failed);
    onProgress?.call(progress());
    for (final MapEntry(key: path, value: download) in unique.entries) {
      if (_cancellation.isCancelled) break;
      switch (await process((path: path, download: download))) {
        case CoverBackfillOutcome.added:
          added++;
        case CoverBackfillOutcome.failed:
          failed++;
        case CoverBackfillOutcome.deferred || CoverBackfillOutcome.skipped:
          break;
      }
      if (_cancellation.isCancelled) break;
      checked++;
      onProgress?.call(progress());
    }
    return progress();
  }

  Future<CoverBackfillOutcome> process(
    CoverFile file, {
    bool Function()? canProceed,
  }) async {
    bool ready() => !_cancellation.isCancelled && (canProceed?.call() ?? true);
    if (!ready()) return CoverBackfillOutcome.deferred;
    try {
      final tags = await TrackMetadata.missingCoverTags(file.path);
      if (tags == null) return CoverBackfillOutcome.skipped;
      if (!ready()) return CoverBackfillOutcome.deferred;
      final bytes = await _cancellation.run(() => _cover(tags, file.download));
      if (!ready()) return CoverBackfillOutcome.deferred;
      if (bytes != null &&
          await TrackMetadata.embedCover(file.path, bytes, expected: tags)) {
        return CoverBackfillOutcome.added;
      }
      // A picture the song has but that couldn't be fetched is tried again
      // sooner than a song without any.
      return bytes == null && file.download?.artUrl != null ? CoverBackfillOutcome.failed : CoverBackfillOutcome.skipped;
    } catch (_) {
      return ready()
          ? CoverBackfillOutcome.failed
          : CoverBackfillOutcome.deferred;
    }
  }

  Future<Uint8List?> _cover(CoverTags tags, Track? download) async {
    if (download != null) {
      final embedded = artwork.archivePathFor(download);
      if (embedded != null) return File(embedded).readAsBytes();
      var own = download.artBytes;
      if (own == null) {
        if (download.artUrl case final url?) own = await _loadCover(url, temporary: false);
      }
      if (own != null) return hasVideoFrame(download) ? compute(cropWideCover, own) : own;
    }
    if (artwork.offline || _cancellation.isCancelled) return null;
    final match = await _catalog.lookup(tags);
    if (match == null || artwork.offline || _cancellation.isCancelled) {
      return null;
    }
    return _loadCover(match.toString(), temporary: download == null);
  }

  Future<Uint8List?> _loadCover(String url, {required bool temporary}) async {
    if (!artwork.offline) await artwork.cache(url, forDisplay: temporary);
    final path = artwork.pathFor(url);
    return path == null ? null : File(path).readAsBytes();
  }
}
