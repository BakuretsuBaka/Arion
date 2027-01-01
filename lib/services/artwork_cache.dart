import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/track.dart';
import '../sources/source.dart' show httpClient, userAgent;
import '../core/task_slots.dart';

/// Durable covers for downloads, shared by tracks that use the same image.
class ArtworkCache extends ChangeNotifier {
  ArtworkCache(this.directory);

  final Directory directory;
  final _pending = <String, Future<void>>{};
  final _paths = <String, (String?, DateTime)>{};
  final _covers = TaskSlots(3);
  final _embedded = TaskSlots(2);
  final _lookups = <String, bool>{};
  final _fetchAttempts = <String, DateTime>{};
  bool _offline = false;
  bool get offline => _offline;
  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (!value) {
      _paths.removeWhere((_, entry) => entry.$1 == null);
      _fetchAttempts.clear();
    }
  }

  File _file(String url) =>
      File(p.join(directory.path, sha256.convert(utf8.encode(url)).toString()));

  Directory get _browserDirectory =>
      Directory(p.join(directory.path, 'browse'));
  File _browserFile(String url) =>
      File(p.join(_browserDirectory.path, p.basename(_file(url).path)));
  final _persist = <String>{};
  bool _trimming = false;
  int _browseWrites = 0;

  String? pathFor(String? url, {bool verify = true}) {
    if (url == null) return null;
    if (!verify) return pathForDisplay(url);
    final file = _file(url);
    final cached = _browserFile(url);
    final path = file.existsSync()
        ? file.path
        : cached.existsSync()
        ? cached.path
        : null;
    _rememberPath(url, path);
    return path;
  }

  String? pathForDisplay(String url, {bool fetch = false}) {
    final known = _paths[url];
    final now = DateTime.now();
    fetch = fetch && !offline;
    final attempted = _fetchAttempts[url];
    if (known != null &&
        now.difference(known.$2) < const Duration(seconds: 30) &&
        (known.$1 != null ||
            !fetch ||
            (attempted != null &&
                now.difference(attempted) < const Duration(seconds: 30)))) {
      return known.$1;
    }
    if (_lookups.containsKey(url)) {
      if (fetch) _lookups[url] = true;
      return known?.$1;
    }
    _lookups[url] = fetch;
    scheduleMicrotask(() async {
      try {
        if (_lookups[url] != true || offline) {
          final file = _file(url);
          final cached = url.startsWith('embedded:') ? null : _browserFile(url);
          final path = await file.exists()
              ? file.path
              : cached != null && await cached.exists()
              ? cached.path
              : null;
          // A concurrent download or cover extraction may have resolved it already.
          if (!(_paths[url]?.$2.isAfter(now) ?? false)) {
            _rememberPath(url, path);
            if (path != known?.$1) notifyListeners();
          }
          if (_paths[url]?.$1 != null) return;
        }
        if (_lookups[url] == true && !offline) {
          await cache(url, forDisplay: true);
        }
      } on FileSystemException {
        _rememberPath(url, null);
      } finally {
        _lookups.remove(url);
      }
    });
    return known?.$1;
  }

  void _rememberPath(String key, String? path) {
    _paths.remove(key);
    _paths[key] = (path, DateTime.now());
    if (_paths.length > 1024) _paths.remove(_paths.keys.first);
  }

  static String _archiveKey(Track track) => 'embedded:${track.id}';

  String? archivePathFor(Track track, {bool verify = true}) =>
      track.origin == TrackOrigin.archive
      ? pathFor(_archiveKey(track), verify: verify)
      : null;

  final _withoutEmbeddedArt = <String>{};

  /// Archive's MP3s can carry a cover that differs from the item thumbnail.
  /// Read the ID3 tag on playback, with a bounded range for streamed files.
  Future<void> cacheArchiveCover(
    Track track, {
    String? localPath,
    Map<String, String>? headers,
  }) {
    final key = _archiveKey(track);
    if (track.origin != TrackOrigin.archive ||
        archivePathFor(track) != null ||
        (localPath == null && (offline || _withoutEmbeddedArt.contains(key)))) {
      return Future.value();
    }
    return _pending.putIfAbsent(
      key,
      () => _embedded
          .run(() => _saveArchiveCover(track, key, localPath, headers))
          .whenComplete(() {
            _pending.remove(key);
          }),
    );
  }

  Future<void> _saveArchiveCover(
    Track track,
    String key,
    String? localPath,
    Map<String, String>? headers,
  ) async {
    if (offline && localPath == null) return;
    final done = Completer<void>();
    Directory? work;
    try {
      final String path;
      if (localPath != null) {
        path = localPath;
      } else {
        final uri = Uri.tryParse(track.uri ?? '');
        if (uri == null || uri.scheme != 'https' || uri.host != 'archive.org') {
          return;
        }
        const maxTagSize = 2 * 1024 * 1024;
        // Only the start of the file is read; finishing aborts the rest.
        final request = http.AbortableRequest('GET', uri, abortTrigger: done.future)
          ..headers.addAll(headers ?? const {})
          ..headers['Range'] = 'bytes=0-${maxTagSize - 1}';
        final response = await httpClient
            .send(request)
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 206 && response.statusCode != 200) return;
        final bytes = BytesBuilder();
        int? tagLength;
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 6),
        )) {
          if (offline) return;
          final remaining = (tagLength ?? maxTagSize) - bytes.length;
          bytes.add(
            chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
          );
          if (tagLength == null && bytes.length >= 10) {
            final head = bytes.toBytes();
            if (head[0] != 73 || head[1] != 68 || head[2] != 51) {
              _markWithoutEmbeddedArt(key);
              return;
            }
            final size = head.sublist(6, 10);
            if (size.any((value) => value > 127)) return;
            tagLength =
                10 + size.fold(0, (length, value) => (length << 7) + value);
            if (tagLength > maxTagSize) return;
          }
          if (tagLength != null && bytes.length >= tagLength) break;
        }
        if (tagLength == null || bytes.length < tagLength) return;
        await directory.create(recursive: true);
        work = await directory.createTemp('id3-');
        path = p.join(work.path, 'tag');
        await File(path).writeAsBytes(bytes.takeBytes().sublist(0, tagLength));
      }
      final bytes = await Isolate.run(
        () => _embeddedCover(path, tagOnly: localPath == null),
      );
      if (bytes == null) {
        if (localPath == null) _markWithoutEmbeddedArt(key);
        return;
      }
      await directory.create(recursive: true);
      final file = _file(key);
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes);
      await part.rename(file.path);
      _rememberPath(key, file.path);
      notifyListeners();
    } catch (_) {
      // Keep the item thumbnail if the file or its embedded tags are unavailable.
    } finally {
      done.complete();
      if (work != null) {
        try {
          await work.delete(recursive: true);
        } on FileSystemException {
          // A temporary tag is not needed for playback.
        }
      }
    }
  }

  void _markWithoutEmbeddedArt(String key) {
    if (_withoutEmbeddedArt.length >= 512) {
      _withoutEmbeddedArt.remove(_withoutEmbeddedArt.first);
    }
    _withoutEmbeddedArt.add(key);
  }

  Future<void> cache(String? url, {bool forDisplay = false}) {
    if (offline || url == null) return Future.value();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      return Future.value();
    }
    if (!forDisplay) _persist.add(url);
    _fetchAttempts.remove(url);
    _fetchAttempts[url] = DateTime.now();
    if (_fetchAttempts.length > 1024) {
      _fetchAttempts.remove(_fetchAttempts.keys.first);
    }
    return _pending.putIfAbsent(url, () async {
      final file = _file(url);
      final cached = _browserFile(url);
      final oldPath = _paths[url]?.$1;
      try {
        if (await file.exists()) {
          _rememberPath(url, file.path);
          return;
        }
        if (!await cached.exists()) {
          final destination = _persist.contains(url) ? file : cached;
          await _covers.run(() => _fetch(uri, destination));
          if (destination.path == cached.path) _browseWrites++;
        }
        var path = await file.exists()
            ? file.path
            : await cached.exists()
            ? cached.path
            : null;
        if (path == cached.path && _persist.contains(url)) {
          await directory.create(recursive: true);
          final staged = File('${file.path}.promote');
          await cached.copy(staged.path);
          await staged.rename(file.path);
          path = file.path;
        }
        _rememberPath(url, path);
      } on FileSystemException {
        _rememberPath(url, null);
      } finally {
        if (_fetchAttempts.containsKey(url)) {
          _fetchAttempts[url] = DateTime.now();
        }
        _persist.remove(url);
        _pending.remove(url);
        if (_paths[url]?.$1 != oldPath) notifyListeners();
        if (_browseWrites >= 8 && !_trimming) unawaited(_trimBrowserCache());
      }
    });
  }

  Future<void> _trimBrowserCache() async {
    _trimming = true;
    _browseWrites = 0;
    try {
      final files = <(File, FileStat)>[];
      await for (final entity in _browserDirectory.list()) {
        if (entity is File && !entity.path.endsWith('.part')) {
          files.add((entity, await entity.stat()));
        }
      }
      var size = files.fold<int>(0, (total, entry) => total + entry.$2.size);
      const maximumBytes = 128 * 1024 * 1024;
      if (size <= maximumBytes) return;
      files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (file, stat) in files) {
        if (size <= maximumBytes) break;
        try {
          await file.delete();
          _paths.removeWhere((_, entry) => entry.$1 == file.path);
          size -= stat.size;
        } on FileSystemException {
          // A simultaneously used image can be removed on a later pass.
        }
      }
    } on FileSystemException {
      // The cache directory may have been cleared.
    } finally {
      _trimming = false;
    }
  }

  Future<void> backfill(Iterable<Track> tracks) async {
    for (final url in tracks.map((track) => track.artUrl).toSet()) {
      if (offline) return;
      // One that is there is found when it is shown. Announcing them all
      // would push the covers on screen out of memory.
      if (url == null || await _file(url).exists().onError<FileSystemException>((_, _) => false)) continue;
      await cache(url);
    }
  }

  Future<void> _fetch(Uri uri, File file) async {
    if (offline) return;
    final done = Completer<void>();
    final tmp = File('${file.path}.part');
    try {
      final req = http.AbortableRequest('GET', uri, abortTrigger: done.future)..headers['User-Agent'] = userAgent;
      final response = await httpClient
          .send(req)
          .timeout(const Duration(seconds: 10));
      final contentType = response.headers['content-type'];
      if (response.statusCode != 200 ||
          (contentType != null &&
              !contentType.startsWith('image/') &&
              !contentType.startsWith('application/octet-stream'))) {
        return;
      }
      const limit = 8 * 1024 * 1024;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 10),
      )) {
        if (offline || bytes.length + chunk.length > limit) return;
        bytes.add(chunk);
      }
      if (bytes.isEmpty) return;
      await file.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes.takeBytes());
      await tmp.rename(file.path);
    } catch (_) {
      // A missing cover should never prevent an audio download.
    } finally {
      done.complete();
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } on FileSystemException {
          // A failed cleanup can be retried on the next download.
        }
      }
    }
  }
}

Uint8List? _embeddedCover(String path, {required bool tagOnly}) {
  final file = File(path);
  final List<Picture> pictures;
  if (tagOnly) {
    final reader = file.openSync();
    try {
      pictures = ID3v2Parser(fetchImage: true).parse(reader).pictures;
    } finally {
      reader.closeSync();
    }
  } else {
    pictures = readMetadata(file, getImage: true).pictures;
  }
  final cover =
      pictures
          .where((picture) => picture.pictureType == PictureType.coverFront)
          .firstOrNull ??
      pictures.firstOrNull;
  return cover?.bytes;
}
