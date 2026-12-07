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
import '../sources/source.dart' show userAgent;
import '../core/task_slots.dart';

/// Durable covers for downloads, shared by tracks that use the same image.
class ArtworkCache extends ChangeNotifier {
  ArtworkCache(this.directory);

  final Directory directory;
  final _pending = <String, Future<void>>{};
  final _paths = <String, (String?, DateTime)>{};
  final _covers = TaskSlots(3);
  final _embedded = TaskSlots(2);
  bool offline = false;

  File _file(String url) =>
      File(p.join(directory.path, sha256.convert(utf8.encode(url)).toString()));

  String? pathFor(String? url, {bool verify = true}) {
    if (url == null) return null;
    final now = DateTime.now();
    final known = _paths[url];
    if (!verify && known != null && now.difference(known.$2) < const Duration(seconds: 30)) {
      return known.$1;
    }
    final knownPath = known?.$1;
    final file = knownPath == null ? _file(url) : File(knownPath);
    final path = file.existsSync() ? file.path : null;
    _rememberPath(url, path);
    return path;
  }

  void _rememberPath(String key, String? path) {
    _paths.remove(key);
    _paths[key] = (path, DateTime.now());
    if (_paths.length > 1024) _paths.remove(_paths.keys.first);
  }

  static String _archiveKey(Track track) => 'embedded:${track.id}';

  String? archivePathFor(Track track, {bool verify = true}) =>
      track.origin == TrackOrigin.archive ? pathFor(_archiveKey(track), verify: verify) : null;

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
      () => _embedded.run(() => _saveArchiveCover(track, key, localPath, headers)).whenComplete(() {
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
    final client = http.Client();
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
        final request = http.Request('GET', uri)
          ..headers.addAll(headers ?? const {})
          ..headers['Range'] = 'bytes=0-${maxTagSize - 1}';
        final response = await client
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
      client.close();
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
    if (_withoutEmbeddedArt.length >= 512) _withoutEmbeddedArt.remove(_withoutEmbeddedArt.first);
    _withoutEmbeddedArt.add(key);
  }

  Future<void> cache(String? url) {
    if (offline || url == null || pathFor(url) != null) return Future.value();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      return Future.value();
    }
    return _pending.putIfAbsent(
      url,
      () => _covers.run(() => _fetch(uri, url, _file(url))).whenComplete(() {
        _pending.remove(url);
      }),
    );
  }

  Future<void> backfill(Iterable<Track> tracks) async {
    for (final url in tracks.map((track) => track.artUrl).toSet()) {
      if (offline) return;
      await cache(url);
    }
  }

  Future<void> _fetch(Uri uri, String key, File file) async {
    if (offline) return;
    final client = http.Client();
    final tmp = File('${file.path}.part');
    try {
      final req = http.Request('GET', uri)..headers['User-Agent'] = userAgent;
      final response = await client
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
      await directory.create(recursive: true);
      await tmp.writeAsBytes(bytes.takeBytes());
      await tmp.rename(file.path);
      _rememberPath(key, file.path);
      notifyListeners();
    } catch (_) {
      // A missing cover should never prevent an audio download.
    } finally {
      client.close();
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync();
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
