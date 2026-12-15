import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Where joined HLS streams are kept (temporary; Settings can clear it).
Future<Directory> hlsCacheDirectory() async =>
    Directory(p.join((await getTemporaryDirectory()).path, 'arion_hls'));

/// Turns an HLS playlist (a `.m3u8` list of short audio chunks) into one
/// ordinary audio file.
///
/// SoundCloud now serves its streams only as HLS, and the audio-only libmpv
/// build Arion ships can't read playlists ("Failed to recognize file format").
/// The chunks are fragmented MP4 (or MPEG-TS), so writing the init section
/// followed by every chunk gives a file any player opens. Chunks are written
/// as they arrive, so even a long DJ mix only keeps a few in memory.
class HlsFlattener {
  HlsFlattener(this.cacheDir, {http.Client? client}) : _client = client ?? http.Client();

  final Directory cacheDir;
  final http.Client _client;
  final _inFlight = <String, Future<String>>{};
  DateTime? _lastCleanup;

  static bool isHls(String url, {String? protocol}) =>
      (protocol?.contains('m3u8') ?? false) || Uri.tryParse(url)?.path.endsWith('.m3u8') == true;

  /// Downloads [playlistUrl]'s chunks into one file and returns its path.
  Future<String> flatten(String playlistUrl, {Map<String, String>? headers}) async {
    final base = Uri.parse(playlistUrl);
    final key = sha256.convert(utf8.encode(base.toString())).toString();
    return _inFlight.putIfAbsent(
      key,
      () => _flatten(base, key, headers).whenComplete(() {
        _inFlight.remove(key);
      }),
    );
  }

  /// Joins the initialization segment and audio fragments of an MP4 stream.
  Future<String> joinMp4Segments(List<Uri> parts) {
    final key = sha256.convert(utf8.encode(parts.join('\n'))).toString();
    return _inFlight.putIfAbsent(
      key,
      () => _join(parts, key, 'm4a', null).whenComplete(() {
        _inFlight.remove(key);
      }),
    );
  }

  Future<String> _flatten(Uri base, String key, Map<String, String>? headers) async {
    var playlist = await _text(base, headers);
    // A master playlist points at the real one(s); take the first.
    if (playlist.contains('#EXT-X-STREAM-INF')) {
      final variant = _lines(playlist).firstWhere((l) => !l.startsWith('#'), orElse: () => '');
      if (variant.isEmpty) throw const HttpException('Empty HLS master playlist');
      final variantUri = base.resolve(variant);
      playlist = await _text(variantUri, headers);
      return _media(variantUri, playlist, key, headers);
    }
    return _media(base, playlist, key, headers);
  }

  Future<String> _media(Uri base, String playlist, String key, Map<String, String>? headers) async {
    if (RegExp(r'#EXT-X-KEY:.*METHOD=(?!NONE)').hasMatch(playlist)) {
      throw const HttpException('This stream is encrypted');
    }
    // Segments that are slices of one file, or an initialisation part that
    // changes midway, can't be joined by fetching whole files in order: say
    // so rather than make a broken song.
    final maps = {for (final m in RegExp(r'#EXT-X-MAP:.*URI="([^"]+)"').allMatches(playlist)) m.group(1)};
    if (playlist.contains('#EXT-X-BYTERANGE') || maps.length > 1) {
      throw const HttpException('This stream layout is not supported');
    }
    final init = maps.firstOrNull;
    final segments = [for (final l in _lines(playlist)) if (!l.startsWith('#')) base.resolve(l)];
    if (segments.isEmpty) throw const HttpException('Empty HLS playlist');
    final ext = init != null || segments.first.path.endsWith('.m4s') || segments.first.path.endsWith('.mp4') ? 'm4a' : 'ts';
    final parts = [if (init != null) base.resolve(init), ...segments];
    return _join(parts, key, ext, headers);
  }

  Future<String> _join(List<Uri> parts, String key, String ext, Map<String, String>? headers) async {
    await cacheDir.create(recursive: true);
    final now = DateTime.now();
    if (_lastCleanup == null || now.difference(_lastCleanup!) > const Duration(hours: 1)) {
      _lastCleanup = now;
      await _cleanUp();
    }
    final out = File(p.join(cacheDir.path, '$key.$ext'));
    if (await out.exists() && await out.length() > 0) return out.path;
    final tmp = File('${out.path}.part');
    final sink = tmp.openWrite();
    try {
      await _download(parts, headers, sink.add);
    } catch (_) {
      await sink.close();
      await tmp.delete().catchError((Object _) => tmp);
      rethrow;
    }
    await sink.close();
    await tmp.rename(out.path);
    return out.path;
  }

  /// Fetches [parts] a few at a time and hands them to [write] in order as
  /// soon as they can be, so at most [window] chunks wait in memory even for
  /// a multi-hour mix.
  Future<void> _download(List<Uri> parts, Map<String, String>? headers, void Function(List<int>) write,
      {int workers = 6, int window = 12}) async {
    final ready = <int, List<int>>{};
    var next = 0, written = 0;
    var failed = false;
    Completer<void>? moved;
    void wake() {
      final waiting = moved;
      moved = null;
      waiting?.complete();
    }

    Future<void> worker() async {
      while (next < parts.length && !failed) {
        // Don't run too far ahead of the writer.
        while (next - written >= window && !failed) {
          await (moved ??= Completer<void>()).future;
        }
        if (failed || next >= parts.length) return;
        final i = next++;
        try {
          ready[i] = await _bytes(parts[i], headers);
        } catch (_) {
          failed = true; // the others stop instead of waiting forever
          wake();
          rethrow;
        }
        while (ready.containsKey(written)) {
          write(ready.remove(written)!);
          written++;
        }
        wake();
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  }

  static List<String> _lines(String s) => [for (final l in s.split('\n')) if (l.trim().isNotEmpty) l.trim()];

  Future<String> _text(Uri u, Map<String, String>? headers) async =>
      utf8.decode(await _bytes(u, headers), allowMalformed: true);

  Future<List<int>> _bytes(Uri u, Map<String, String>? headers) async {
    for (var attempt = 0;; attempt++) {
      try {
        final r = await _client.get(u, headers: headers).timeout(const Duration(seconds: 20));
        if (r.statusCode == 200) return r.bodyBytes;
        throw HttpException('HTTP ${r.statusCode}', uri: u);
      } catch (_) {
        if (attempt >= 2) rethrow;
        await Future.delayed(Duration(milliseconds: 300 * (attempt + 1)));
      }
    }
  }

  /// Joined files are only needed while a song plays; drop day-old ones.
  Future<void> _cleanUp() async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(days: 1));
      await for (final f in cacheDir.list()) {
        if (f is File && (await f.stat()).modified.isBefore(cutoff)) await f.delete();
      }
    } catch (e) {
      debugPrint('Could not clean the stream cache: $e');
    }
  }
}
