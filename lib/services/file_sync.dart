import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../l10n/tr.dart';
import 'library.dart' show audioExtensions;

/// The files paired devices hand each other (see device_sync.dart): listing
/// your music, and fetching a file safely.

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

class SyncException implements Exception {
  const SyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The receiving side.
class FileSyncClient {
  FileSyncClient(this.host, this.port, {this.sign, this.open, this.wait = const Duration(seconds: 30)});

  /// How long nothing may arrive.
  final Duration wait;

  /// Proves who is asking, for paired devices (see device_sync.dart).
  final void Function(HttpClientRequest request)? sign;

  /// Decrypts what a paired device sends.
  final Stream<List<int>> Function(HttpClientRequest request, HttpClientResponse response)? open;

  final String host;
  final int port;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 6);

  Uri _uri(String path) => Uri(scheme: 'http', host: host, port: port, path: path);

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
  Future<String> fetch(SyncEntry e, String root, {bool Function()? cancelled, bool keepExisting = false}) async {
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
      final res = await req.close().timeout(wait);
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
        await for (final chunk in arriving.timeout(wait)) {
          if (cancelled?.call() ?? false) throw const SyncException('cancelled');
          received += chunk.length;
          if (received > e.size) throw const SyncException('File exceeded its advertised size');
          await output.writeFrom(chunk);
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
    final put = keepExisting ? _claim(dest) : dest;
    try {
      part.renameSync(put);
    } catch (_) {
      // Not the empty file that only held the name.
      if (keepExisting) File(put).deleteSync();
      rethrow;
    }
    try {
      if (e.modifiedMs > 0) await File(put).setLastModified(DateTime.fromMillisecondsSinceEpoch(e.modifiedMs));
    } catch (e) {
      debugPrint('Could not keep the date of a file: $e');
    }
    return put;
  }
}

String formatBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).ceil()} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1048576).toStringAsFixed(b < 10 * 1048576 ? 1 : 0)} MB';
  return '${(b / 1073741824).toStringAsFixed(1)} GB';
}
