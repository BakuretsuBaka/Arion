import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../l10n/tr.dart';
import 'jam.dart' show LocalAddress, decodeJamCode, encodeJamCode, localAddresses;
import 'library.dart' show audioExtensions;

/// Copies music between your own devices over Wi-Fi (or one device's
/// hotspot), like Spotify's local files sync. One device shares its music
/// folders with a code, the other picks folders and gets the files it doesn't
/// have yet. Nothing goes through a server, and the sharing side only ever
/// hands out the audio files from its own music folders, read-only.

/// One file in a shared library.
class SyncEntry {
  const SyncEntry(this.id, this.path, this.size, this.modifiedMs);

  /// Position in the host's list; the only thing a client asks for.
  final int id;

  /// Relative path, '/'-separated, starting with the name of the shared folder.
  final String path;
  final int size;
  final int modifiedMs;

  String get folder => path.split('/').first;
}

class _HostFile {
  _HostFile(this.abs, this.rel, this.size, this.modifiedMs);
  final String abs, rel;
  final int size, modifiedMs;
}

List<_HostFile> _listFolders(List<String> folders) {
  final out = <_HostFile>[];
  final labels = <String>{};
  for (final folder in folders) {
    final dir = Directory(folder);
    if (!dir.existsSync()) continue;
    var label = p.basename(folder);
    if (label.isEmpty || label == '.' || label == '..') label = 'Music';
    var unique = label;
    for (var n = 2; !labels.add(unique); n++) {
      unique = '$label ($n)';
    }
    try {
      for (final e in dir.listSync(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        if (!audioExtensions.contains(p.extension(e.path).toLowerCase())) continue;
        final st = e.statSync();
        final rel = p.split(p.relative(e.path, from: folder)).join('/');
        out.add(_HostFile(e.path, '$unique/$rel', st.size, st.modified.millisecondsSinceEpoch));
      }
    } catch (_) {}
  }
  return out;
}

/// The sharing side: a small read-only HTTP server.
class FileSyncServer {
  FileSyncServer(this.folders, {this.bindAddress});

  final List<String> folders;
  final InternetAddress? bindAddress;
  HttpServer? _server;
  List<_HostFile> _files = const [];
  int token = 0;
  int port = 0;
  int requests = 0;

  int get fileCount => _files.length;
  int get totalBytes => _files.fold(0, (a, f) => a + f.size);

  Future<void> start() async {
    _files = await Isolate.run(() => _listFolders(folders));
    token = Random.secure().nextInt(65536);
    _server = await HttpServer.bind(bindAddress ?? InternetAddress.anyIPv4, 0);
    port = _server!.port;
    _server!.listen(_handle, onError: (_) {});
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      if (req.method != 'GET' || req.uri.queryParameters['k'] != '$token') {
        res.statusCode = HttpStatus.forbidden;
        return;
      }
      final seg = req.uri.pathSegments;
      if (seg.length == 1 && seg[0] == 'manifest') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'v': 1,
          'files': [
            for (var i = 0; i < _files.length; i++) {'i': i, 'p': _files[i].rel, 's': _files[i].size, 'm': _files[i].modifiedMs},
          ],
        }));
        return;
      }
      if (seg.length == 2 && seg[0] == 'file') {
        final i = int.tryParse(seg[1]);
        if (i == null || i < 0 || i >= _files.length) {
          res.statusCode = HttpStatus.notFound;
          return;
        }
        final f = File(_files[i].abs);
        final len = await f.length();
        var start = 0;
        var status = HttpStatus.ok;
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null) {
          final m = RegExp(r'^bytes=(\d+)-$').firstMatch(range);
          final s = m == null ? null : int.tryParse(m.group(1)!);
          if (s == null || s > len) {
            res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            return;
          }
          start = s;
          status = HttpStatus.partialContent;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${len - 1}/$len');
        }
        requests++;
        res.statusCode = status;
        res.headers.contentType = ContentType.binary;
        res.contentLength = len - start;
        await res.addStream(f.openRead(start));
        return;
      }
      res.statusCode = HttpStatus.notFound;
    } catch (_) {
      try {
        res.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }
}

class SyncException implements Exception {
  const SyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The receiving side.
class FileSyncClient {
  FileSyncClient(this.host, this.port, this.token);

  /// From the code the other device shows; null if it isn't a valid code.
  static FileSyncClient? fromCode(String code) {
    final a = decodeJamCode(code);
    return a == null ? null : FileSyncClient(a.host, a.port, a.token);
  }

  final String host;
  final int port;
  final int token;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 6);

  Uri _uri(String path) => Uri(scheme: 'http', host: host, port: port, path: path, queryParameters: {'k': '$token'});

  void close() => _http.close(force: true);

  /// A relative path from the other device, made safe: no "..", no drive
  /// letters, no absolute paths, nothing but audio files. Null = refuse.
  static String? safePath(Object? raw) {
    if (raw is! String || raw.isEmpty || raw.length > 600) return null;
    if (raw.contains('\\') || raw.contains('\u0000') || raw.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(raw)) return null;
    final parts = raw.split('/');
    if (parts.length < 2 || parts.any((s) => s.isEmpty || s == '.' || s == '..')) return null;
    if (!audioExtensions.contains(p.extension(raw).toLowerCase())) return null;
    return raw;
  }

  Future<List<SyncEntry>> manifest() async {
    try {
      final req = await _http.getUrl(_uri('/manifest'));
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        throw SyncException(tr('The other device refused. Check the code and start sharing again.'));
      }
      final body = await utf8.decoder.bind(res).join().timeout(const Duration(seconds: 60));
      final j = jsonDecode(body);
      final out = <SyncEntry>[];
      for (final f in (j is Map && j['files'] is List ? j['files'] as List : const [])) {
        if (f is! Map) continue;
        final path = safePath(f['p']);
        final id = f['i'], size = f['s'], m = f['m'];
        if (path == null || id is! int || size is! int || size < 0) continue;
        out.add(SyncEntry(id, path, size, m is int ? m : 0));
      }
      return out;
    } on SyncException {
      rethrow;
    } catch (_) {
      throw SyncException(tr('Couldn’t reach the other device. Both devices need to be on the same Wi-Fi, or one on the other’s hotspot.'));
    }
  }

  /// Where [e] goes under [root].
  static String destination(String root, SyncEntry e) => p.joinAll([root, ...e.path.split('/')]);

  /// Already there with the same size.
  static bool has(String root, SyncEntry e) {
    final f = File(destination(root, e));
    try {
      return f.existsSync() && f.lengthSync() == e.size;
    } catch (_) {
      return false;
    }
  }

  /// Downloads one file to [root], continuing a half-finished copy. The file
  /// only gets its real name when it is complete.
  Future<void> fetch(SyncEntry e, String root, {void Function(int bytes)? onBytes, bool Function()? cancelled}) async {
    final dest = destination(root, e);
    if (!p.isWithin(root, dest)) throw const SyncException('bad path');
    final part = File('$dest.part');
    await part.parent.create(recursive: true);
    var have = part.existsSync() ? part.lengthSync() : 0;
    if (have > e.size) {
      part.deleteSync();
      have = 0;
    }
    if (have < e.size || e.size == 0) {
      final req = await _http.getUrl(_uri('/file/${e.id}'));
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != HttpStatus.ok && res.statusCode != HttpStatus.partialContent) {
        await res.drain<void>();
        throw SyncException('HTTP ${res.statusCode}');
      }
      // A server that ignores Range sends everything again.
      final append = res.statusCode == HttpStatus.partialContent && have > 0;
      if (!append) have = 0;
      final sink = part.openWrite(mode: append ? FileMode.append : FileMode.write);
      try {
        await sink.addStream(res.timeout(const Duration(seconds: 30)).map((chunk) {
          if (cancelled?.call() ?? false) throw const SyncException('cancelled');
          onBytes?.call(chunk.length);
          return chunk;
        }));
      } finally {
        await sink.close();
      }
    }
    if (part.lengthSync() != e.size) {
      throw SyncException(tr('{0} did not arrive completely', [p.basename(dest)]));
    }
    await part.rename(dest);
    try {
      if (e.modifiedMs > 0) await File(dest).setLastModified(DateTime.fromMillisecondsSinceEpoch(e.modifiedMs));
    } catch (_) {}
  }
}

/// Getting a list of files: progress and failures for the page.
class SyncJob extends ChangeNotifier {
  SyncJob(this.client, this.root, this.items) : totalBytes = items.fold(0, (a, e) => a + e.size);

  final FileSyncClient client;
  final String root;
  final List<SyncEntry> items;
  final int totalBytes;

  int doneFiles = 0, failed = 0, doneBytes = 0;
  bool running = false, cancelled = false, finished = false;
  String? error;
  Timer? _tick;

  Future<void> run({int workers = 2}) async {
    if (running) return;
    running = true;
    cancelled = false;
    finished = false;
    var next = 0;
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => notifyListeners());
    Future<void> worker() async {
      while (!cancelled && error == null) {
        if (next >= items.length) return;
        final e = items[next++];
        try {
          await client.fetch(e, root, onBytes: (n) => doneBytes += n, cancelled: () => cancelled);
          doneFiles++;
        } on FileSystemException catch (x) {
          // Out of space or no permission: every other file would fail too.
          error = x.osError?.message.isNotEmpty == true ? x.osError!.message : x.message;
        } catch (x) {
          if (!cancelled) failed++;
        }
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    _tick?.cancel();
    running = false;
    finished = true;
    notifyListeners();
  }

  void cancel() {
    cancelled = true;
    notifyListeners();
  }

  @override
  void dispose() {
    cancelled = true;
    _tick?.cancel();
    super.dispose();
  }
}

/// Sharing from this device (the page's state).
class FileSyncService extends ChangeNotifier {
  FileSyncService({Future<List<LocalAddress>> Function()? findAddresses}) : _findAddresses = findAddresses ?? localAddresses;

  final Future<List<LocalAddress>> Function() _findAddresses;
  FileSyncServer? _server;
  List<LocalAddress> addresses = const [];
  LocalAddress? address;

  bool get sharing => _server != null;
  int get fileCount => _server?.fileCount ?? 0;
  int get totalBytes => _server?.totalBytes ?? 0;
  int get filesSent => _server?.requests ?? 0;

  String? get code => _server == null || address == null ? null : encodeJamCode(address!.ip, _server!.port, _server!.token);

  /// Starts sharing [folders]. Returns an error message, or null.
  Future<String?> start(List<String> folders) async {
    if (sharing) return null;
    addresses = await _findAddresses();
    if (addresses.isEmpty) return tr('Connect to Wi-Fi, or turn on your hotspot, so others can join.');
    final s = FileSyncServer(folders);
    try {
      await s.start();
    } catch (e) {
      return tr('Could not start sharing: {0}', ['$e']);
    }
    if (s.fileCount == 0) {
      await s.stop();
      return tr('There are no music files in your music folders to share.');
    }
    _server = s;
    address = addresses.first;
    notifyListeners();
    return null;
  }

  void selectAddress(LocalAddress a) {
    address = a;
    notifyListeners();
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.stop();
    notifyListeners();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

String formatBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).ceil()} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1048576).toStringAsFixed(b < 10 * 1048576 ? 1 : 0)} MB';
  return '${(b / 1073741824).toStringAsFixed(1)} GB';
}
