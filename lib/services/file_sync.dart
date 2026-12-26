import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../l10n/tr.dart';
import 'jam.dart' show LocalAddress, decodeJamCode, encodeJamCode, localAddresses;
import 'library.dart' show audioExtensions;
import 'wrong_code_guard.dart';
import '../core/errors.dart';

/// Copies music between your own devices over Wi-Fi (or one device's
/// hotspot), like Spotify's local files sync. One device shares its music
/// folders with a code, the other picks folders and gets the files it doesn't
/// have yet. Nothing goes through a server, and the sharing side only ever
/// hands out the audio files from its own music folders, read-only.

/// One file in a shared library.
class SyncEntry {
  const SyncEntry(this.id, this.path, this.size, this.modifiedMs, [this.digest]);

  /// Position in the host's list; the only thing a client asks for.
  final int id;

  /// Relative path, '/'-separated, starting with the name of the shared folder.
  final String path;
  final int size;
  final int modifiedMs;
  final String? digest;

  String get folder => path.split('/').first;
}

/// What sync put under a folder, so a newer version of a song replaces it, but
/// only while it is still as sync left it.
class SyncLedger {
  SyncLedger._(this._file, this._entries);
  final File _file;

  /// Manifest path → which numbered name it went to, and its digest.
  final Map<String, (int, String)> _entries;
  bool _changed = false;

  static Future<SyncLedger> load(String root) async {
    final file = File(p.join(root, '.arion-synced.json'));
    final entries = <String, (int, String)>{};
    try {
      final j = jsonDecode(await file.readAsString());
      if (j is Map) {
        for (final MapEntry(:key, :value) in j.entries) {
          if (key is String) {
            if (value case [final int n, final String digest] when n >= 1 && n < 100) entries[key] = (n, digest);
          }
        }
      }
    } on FileSystemException {
      // Nothing synced here yet.
    } on FormatException {
      // Damaged: nothing is replaced, only added.
    }
    return SyncLedger._(file, entries);
  }

  void _note(String path, int n, String? digest) {
    if (digest == null || _entries[path] == (n, digest)) return;
    _entries[path] = (n, digest);
    _changed = true;
  }

  void save() {
    if (!_changed) return;
    try {
      _file.parent.createSync(recursive: true);
      final part = File('${_file.path}.part')
        ..writeAsStringSync(jsonEncode({for (final MapEntry(:key, value: (n, digest)) in _entries.entries) key: [n, digest]}), flush: true);
      part.renameSync(_file.path);
      _changed = false;
    } on FileSystemException catch (error) {
      debugPrint('Could not note what was synced: ${error.osError?.errorCode}');
    }
  }
}

/// A file of this device that sync can hand out.
class HostFile {
  HostFile(this.abs, this.rel, this.size, this.modifiedMs, this.digest);
  final String abs, rel;
  final int size, modifiedMs;
  final String digest;
}

Future<String> _digest(File file) async => (await sha256.bind(file.openRead()).first).toString();

/// Lists the audio files to share with their SHA-256. [known] holds digests
/// from earlier shares by path: [size, modifiedMs, changedMs, digest].
/// The change time (ctime) is in there because tools can put back the
/// modified time after editing a file, but not the change time. Unchanged files
/// reuse theirs, so only new or edited files are read again.
Future<(List<HostFile>, Map<String, List<Object>>)> listSharedFiles(
    List<String> folders, Map<String, List<Object>> known) async {
  final out = <HostFile>[];
  final digests = <String, List<Object>>{};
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
        // Arion's own half-made files (downloads, tag writing) aren't music yet.
        if (p.split(p.relative(e.path, from: folder)).any((part) => part.startsWith('.arion'))) continue;
        try {
          final st = await e.stat();
          final modified = st.modified.millisecondsSinceEpoch;
          final changed = st.changed.millisecondsSinceEpoch;
          final String digest;
          if (known[e.path] case [final int size, final int ms, final int ch, final String d]
              when size == st.size && ms == modified && ch == changed) {
            digest = d;
          } else {
            digest = await _digest(e);
            final after = await e.stat();
            if (st.size != after.size || st.modified != after.modified) continue;
          }
          digests[e.path] = [st.size, modified, changed, digest];
          final rel = p.split(p.relative(e.path, from: folder)).join('/');
          out.add(HostFile(e.path, '$unique/$rel', st.size, st.modified.millisecondsSinceEpoch, digest));
        } on FileSystemException {
          // A file can disappear or become unreadable during the scan.
          continue;
        }
      }
    } catch (e) {
      debugPrint('Could not list a shared folder: $e');
    }
  }
  return (out, digests);
}

/// The sharing side: a small read-only HTTP server.
class FileSyncServer {
  FileSyncServer(this.folders, {this.bindAddress, this.digestCache});

  final List<String> folders;
  final InternetAddress? bindAddress;

  /// Where file digests are kept between shares (optional).
  final File? digestCache;
  HttpServer? _server;
  List<HostFile> _files = const [];
  int token = 0;
  int port = 0;
  WrongCodeGuard _guard = WrongCodeGuard();
  int requests = 0;

  int get fileCount => _files.length;
  int get totalBytes => _files.fold(0, (a, f) => a + f.size);

  Future<void> start() async {
    final roots = folders;
    final known = await _readDigests();
    final (files, digests) = await Isolate.run(() => listSharedFiles(roots, known));
    _files = files;
    await _writeDigests(digests);
    token = Random.secure().nextInt(65536);
    _guard = WrongCodeGuard();
    _server = await HttpServer.bind(bindAddress ?? InternetAddress.anyIPv4, 0);
    port = _server!.port;
    _server!.listen(_handle, onError: (_) {});
  }

  Future<Map<String, List<Object>>> _readDigests() async {
    final f = digestCache;
    if (f == null) return const {};
    try {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return {
        for (final e in j.entries)
          if (e.value case [final int s, final int m, final int c, final String d]) e.key: [s, m, c, d],
      };
    } catch (_) {
      return const {}; // none yet, or damaged: digests are made again
    }
  }

  Future<void> _writeDigests(Map<String, List<Object>> digests) async {
    final f = digestCache;
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(digests));
    } on FileSystemException catch (e) {
      debugPrint('Could not save file digests: $e');
    }
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      if (req.method != 'GET' || !_guard.admit(
              correct: req.uri.queryParameters['k'] == '$token',
              from: req.connectionInfo?.remoteAddress.address ?? '',
            )) {
        res.statusCode = HttpStatus.forbidden;
        return;
      }
      final seg = req.uri.pathSegments;
      if (seg.length == 1 && seg[0] == 'manifest') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'v': 1,
          'files': [
            for (final (i, file) in _files.indexed)
              {'i': i, 'p': file.rel, 's': file.size, 'm': file.modifiedMs, 'sha256': file.digest},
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
          if (s == null || s >= len) {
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
      } catch (_) {
        // The answer has already started.
      }
    } finally {
      try {
        await res.close();
      } catch (_) {
        // The other device already hung up.
      }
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
  FileSyncClient(this.host, this.port, this.token, {this.sign, this.open});

  /// Proves who is asking, for paired devices (see device_sync.dart).
  final void Function(HttpClientRequest request)? sign;

  /// Decrypts what a paired device sends.
  final Stream<List<int>> Function(HttpClientRequest request, HttpClientResponse response)? open;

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
    if (Platform.isWindows && parts.any((s) =>
        RegExp(r'[<>:"|?*\x00-\x1f]|[ .]$').hasMatch(s) ||
        RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)', caseSensitive: false).hasMatch(s))) {
      return null;
    }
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
        final digest = f['sha256'];
        out.add(SyncEntry(id, path, size, m is int ? m : 0,
            digest is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ? digest : null));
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

  static void _checkType(String path, FileSystemEntityType expected) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type != FileSystemEntityType.notFound && type != expected) {
      throw const SyncException('Unsafe sync destination');
    }
  }

  static String _checkedDestination(String root, SyncEntry e, {bool create = false}) {
    final relative = safePath(e.path);
    if (relative == null) throw const SyncException('Unsafe sync destination');
    final parts = relative.split('/');
    _checkType(root, FileSystemEntityType.directory);
    if (create) Directory(root).createSync(recursive: true);
    var parent = root;
    final rootDir = Directory(root);
    final resolvedRoot = rootDir.existsSync() ? rootDir.resolveSymbolicLinksSync() : null;
    for (final name in parts.take(parts.length - 1)) {
      parent = p.join(parent, name);
      _checkType(parent, FileSystemEntityType.directory);
      final dir = Directory(parent);
      if (create) dir.createSync();
      if (resolvedRoot != null && dir.existsSync() && !p.isWithin(resolvedRoot, dir.resolveSymbolicLinksSync())) {
        throw const SyncException('Unsafe sync destination');
      }
    }
    final dest = p.join(parent, parts.last);
    _checkType(dest, FileSystemEntityType.file);
    return dest;
  }

  /// A completed copy is reusable only when its contents match the manifest.
  static Future<bool> has(String root, SyncEntry e, {SyncLedger? ledger}) async {
    if (e.digest == null) return false;
    try {
      final dest = _checkedDestination(root, e);
      // Also under a numbered name, where it went beside another file.
      for (var n = 1; n < 100; n++) {
        final f = File(_numbered(dest, n));
        if (!await f.exists()) return false;
        if (await f.length() == e.size && await _digest(f) == e.digest) {
          ledger?._note(e.path, n, e.digest);
          return true;
        }
      }
      return false;
    } on FileSystemException {
      return false;
    } on SyncException {
      return false;
    }
  }

  static String _numbered(String path, int n) => n == 1 ? path : '${p.withoutExtension(path)} ($n)${p.extension(path)}';

  /// Where [part] can go without losing anything: over the copy sync put
  /// there itself, if that is unchanged, else under a name that is free. With
  /// null, this very file is there already.
  static Future<(int, String?)> _freePlace(String dest, File part, SyncEntry e, SyncLedger ledger) async {
    bool isFile(String path) => FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.file;
    bool isFree(String path) => FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound;
    final mine = await _digest(part);
    for (var n = 1; n < 100; n++) {
      final path = _numbered(dest, n);
      if (isFile(path) && await _digest(File(path)) == mine) return (n, null);
    }
    if (ledger._entries[e.path] case (final n, final digest)) {
      final path = _numbered(dest, n);
      if (isFile(path) && await _digest(File(path)) == digest) return (n, path);
    }
    for (var n = 1; n < 100; n++) {
      if (isFree(_numbered(dest, n))) return (n, _numbered(dest, n));
    }
    throw const SyncException('Too many files of that name');
  }

  /// [wanted], or a numbered name beside it, made ours by creating it: no file
  /// that is there, or appears now, is written over.
  static String _claim(String wanted) {
    final ext = p.extension(wanted), stem = wanted.substring(0, wanted.length - ext.length);
    for (var n = 1; n < 100; n++) {
      final path = n == 1 ? wanted : '$stem ($n)$ext';
      try {
        File(path).createSync(exclusive: true);
        return path;
      } on FileSystemException {
        if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) rethrow;
      }
    }
    throw const SyncException('No free file name');
  }

  /// Key partial copies by both destination and content so a changed source
  /// starts a fresh transfer. Older hosts without digests always send a full copy.
  ///
  /// With [keepExisting], a file that has appeared at the destination stays and
  /// this one gets a numbered name. Returns where it was put.
  Future<String> fetch(SyncEntry e, String root, {void Function(int bytes)? onBytes, bool Function()? cancelled, SyncLedger? ledger, bool keepExisting = false}) async {
    final dest = _checkedDestination(root, e, create: true);
    final partialKey = sha256.convert(utf8.encode('${e.path}\n${e.digest ?? ''}'));
    final part = File(p.join(p.dirname(dest), '.arion-$partialKey.part'));
    _checkType(part.path, FileSystemEntityType.file);
    var have = e.digest != null && part.existsSync() ? part.lengthSync() : 0;
    if (have > e.size) {
      part.deleteSync();
      have = 0;
    }
    if (have < e.size || e.size == 0) {
      final req = await _http.getUrl(_uri('/file/${e.id}'));
      sign?.call(req);
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final append = res.statusCode == HttpStatus.partialContent && have > 0 &&
          res.headers.value(HttpHeaders.contentRangeHeader) == 'bytes $have-${e.size - 1}/${e.size}';
      if (res.statusCode != HttpStatus.ok && !append) {
        await res.drain<void>().timeout(const Duration(seconds: 30));
        throw SyncException('HTTP ${res.statusCode}');
      }
      if (!append) have = 0;
      _checkedDestination(root, e);
      _checkType(part.path, FileSystemEntityType.file);
      final output = await part.open(mode: append ? FileMode.append : FileMode.write);
      try {
        var received = have;
        final Stream<List<int>> arriving = open?.call(req, res) ?? res;
        await for (final chunk in arriving.timeout(const Duration(seconds: 30))) {
          if (cancelled?.call() ?? false) throw const SyncException('cancelled');
          received += chunk.length;
          if (received > e.size) throw const SyncException('File exceeded its advertised size');
          await output.writeFrom(chunk);
          onBytes?.call(chunk.length);
        }
      } finally {
        await output.close();
      }
    }
    _checkedDestination(root, e);
    _checkType(part.path, FileSystemEntityType.file);
    if (part.lengthSync() != e.size) {
      throw SyncException(tr('{0} did not arrive completely', [p.basename(dest)]));
    }
    final matches = e.digest == null || await _digest(part) == e.digest;
    _checkedDestination(root, e);
    _checkType(part.path, FileSystemEntityType.file);
    if (!matches) {
      part.deleteSync();
      throw SyncException(tr('{0} did not arrive completely', [p.basename(dest)]));
    }
    if (cancelled?.call() ?? false) throw const SyncException('cancelled');
    // With a [ledger], a file of that name that isn't sync's own stays.
    final (n, target) = ledger == null ? (1, dest) : await _freePlace(dest, part, e, ledger);
    if (target == null) {
      part.deleteSync();
      ledger?._note(e.path, n, e.digest);
      return dest;
    }
    final put = keepExisting ? _claim(target) : target;
    try {
      part.renameSync(put);
    } catch (_) {
      // Not the empty file that only held the name.
      if (keepExisting) File(put).deleteSync();
      rethrow;
    }
    ledger?._note(e.path, n, e.digest);
    try {
      if (e.modifiedMs > 0) await File(put).setLastModified(DateTime.fromMillisecondsSinceEpoch(e.modifiedMs));
    } catch (e) {
      debugPrint('Could not keep the date of a file: $e');
    }
    return put;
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
  bool _disposed = false;
  final copied = <SyncEntry>{};

  Future<void> run({int workers = 2}) async {
    if (running) return;
    running = true;
    cancelled = false;
    finished = false;
    var next = 0;
    final ledger = await SyncLedger.load(root);
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => notifyListeners());
    Future<void> worker() async {
      while (!cancelled && error == null) {
        if (next >= items.length) return;
        final e = items[next++];
        try {
          await client.fetch(e, root, onBytes: (n) => doneBytes += n, cancelled: () => cancelled, ledger: ledger);
          ledger.save();
          copied.add(e);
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
    if (!_disposed) notifyListeners();
  }

  void cancel() {
    cancelled = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelled = true;
    _tick?.cancel();
    super.dispose();
  }
}

/// Sharing from this device (the page's state).
class FileSyncService extends ChangeNotifier {
  FileSyncService({Future<List<LocalAddress>> Function()? findAddresses, this.digestCache})
      : _findAddresses = findAddresses ?? localAddresses;

  final Future<List<LocalAddress>> Function() _findAddresses;

  /// Keeps file digests between shares so a second share starts quickly.
  final File? digestCache;
  FileSyncServer? _server;
  List<LocalAddress> addresses = const [];
  LocalAddress? address;

  bool get sharing => _server != null;
  int get fileCount => _server?.fileCount ?? 0;
  int get totalBytes => _server?.totalBytes ?? 0;

  String? get code => _server == null || address == null ? null : encodeJamCode(address!.ip, _server!.port, _server!.token);

  /// Starts sharing [folders]. Returns an error message, or null.
  Future<String?> start(List<String> folders) async {
    if (sharing) return null;
    addresses = await _findAddresses();
    if (addresses.isEmpty) return tr('Connect to Wi-Fi, or turn on your hotspot, so others can join.');
    final s = FileSyncServer(folders, digestCache: digestCache);
    try {
      await s.start();
    } catch (e) {
      return tr('Could not start sharing: {0}', [friendlyError(e)]);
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
    // stop() finishes after dispose() when the app is closing.
    if (!_disposed) notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}

String formatBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).ceil()} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1048576).toStringAsFixed(b < 10 * 1048576 ? 1 : 0)} MB';
  return '${(b / 1073741824).toStringAsFixed(1)} GB';
}
