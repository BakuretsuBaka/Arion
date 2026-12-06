import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../core/track.dart';
import '../sources/resolver.dart';
import '../sources/source.dart' show userAgent;

class DownloadJob {
  DownloadJob(this.track);
  final Track track;
  double progress = 0;

  /// Waiting for Wi-Fi.
  bool waiting = false;
  String? path;
  String? error;
  bool get done => path != null;
}

class DownloadService extends ChangeNotifier {
  DownloadService(this.resolver);
  final StreamResolver resolver;

  final Map<String, DownloadJob> jobs = {};

  /// Android: only download over Wi-Fi (or a cable); wait otherwise.
  bool wifiOnly = false;

  bool _unmetered(List<ConnectivityResult> r) =>
      r.isEmpty || r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet) || !r.contains(ConnectivityResult.mobile);

  Future<void> _waitForWifi(DownloadJob job) async {
    if (!wifiOnly || !Platform.isAndroid) return;
    try {
      if (_unmetered(await Connectivity().checkConnectivity())) return;
      job.waiting = true;
      notifyListeners();
      await Connectivity().onConnectivityChanged.firstWhere(_unmetered);
      job.waiting = false;
    } catch (_) {
      job.waiting = false;
    }
  }

  /// Called with the folder after each finished download (to refresh the library).
  VoidCallback? onCompleted;

  /// Called with the track and the saved file path.
  void Function(Track track, String path)? onDownloaded;

  DownloadJob? jobFor(Track t) => jobs[t.id];

  void forget(Track t) {
    if (jobs.remove(t.id) != null) notifyListeners();
  }

  /// yt-dlp downloads are separate processes; run a few at a time.
  /// A short pause after each one before the next starts, so a big batch
  /// (importing a library with downloads on) trickles instead of hammering
  /// the sources.
  final _ytdlpSlots = TaskSlots(3, gap: const Duration(seconds: 1));

  /// Direct downloads, a few at a time too (an offline album or playlist
  /// queues every song at once).
  final _httpSlots = TaskSlots(4, gap: const Duration(milliseconds: 400));

  /// A file name (without extension) not yet used in [folder].
  static String _unique(String folder, Track t) {
    final name = _safe('${t.artist} - ${t.title}');
    bool taken(String n) =>
        _reserved.contains(p.join(folder, n)) ||
        Directory(folder).listSync().any((e) => p.basenameWithoutExtension(e.path) == n);
    var candidate = name;
    for (var n = 2; taken(candidate); n++) {
      candidate = '$name ($n)';
    }
    return candidate;
  }

  /// Names being downloaded right now, so two songs with the same name
  /// don't write to the same file.
  static final Set<String> _reserved = {};

  static String _safe(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();

  Future<void> download(Track track, String folder) async {
    if (!track.isDownloadable) return;
    final existing = jobs[track.id];
    if (existing != null && existing.error == null) return;
    final job = DownloadJob(track);
    jobs[track.id] = job;
    notifyListeners();
    try {
      if (Platform.isAndroid && await Permission.storage.isDenied) {
        await Permission.storage.request();
      }
      await Directory(folder).create(recursive: true);
      await _waitForWifi(job);
      if (StreamResolver.usesYtDlp(track)) {
        final path = await _ytdlpSlots.run(() async {
          final name = _unique(folder, track);
          final key = p.join(folder, name);
          _reserved.add(key);
          try {
            return await resolver.ytdlp.download(track.uri!.substring(StreamResolver.ytdlpScheme.length), folder, name);
          } finally {
            _reserved.remove(key);
          }
        });
        job
          ..progress = 1
          ..path = path;
        onDownloaded?.call(track, path);
        onCompleted?.call();
        notifyListeners();
        return;
      }
      final file = await _httpSlots.run(() => _fetch(track, folder, job));
      job
        ..progress = 1
        ..path = file.path;
      onDownloaded?.call(track, file.path);
      onCompleted?.call();
    } catch (e) {
      job.error = '$e';
    }
    notifyListeners();
  }

  /// Downloads [track] over HTTP into [folder]; returns the finished file.
  Future<File> _fetch(Track track, String folder, DownloadJob job) async {
    final resolved = await resolver.resolve(track);
    final url = resolved.url;
    final ext = track.downloadExtension ?? p.extension(Uri.parse(url).path).replaceFirst('.', '');
    final file = File(p.join(folder, '${_unique(folder, track)}.$ext'));
    final key = p.join(folder, p.basenameWithoutExtension(file.path));
    _reserved.add(key);
    final part = File('${file.path}.part');
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = userAgent
        ..headers.addAll(resolved.headers ?? const {});
      final res = await client.send(req);
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final total = res.contentLength ?? 0;
      final sink = part.openWrite();
      var received = 0;
      var lastNotify = DateTime.now();
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0 && DateTime.now().difference(lastNotify).inMilliseconds > 150) {
            job.progress = received / total;
            lastNotify = DateTime.now();
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
      return await part.rename(file.path);
    } catch (_) {
      // Don't leave half-downloaded files in the music folder.
      if (part.existsSync()) part.deleteSync();
      rethrow;
    } finally {
      client.close();
      _reserved.remove(key);
    }
  }
}

class TaskSlots {
  TaskSlots(this.max, {this.gap = Duration.zero});
  final int max;

  /// How long a slot stays taken after its task ends.
  final Duration gap;
  int _running = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= max) {
      // The slot is handed over by _release, already counted.
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    } else {
      _running++;
    }
    try {
      return await task();
    } finally {
      if (gap == Duration.zero) {
        _release();
      } else {
        Timer(gap, _release);
      }
    }
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      _waiting.removeAt(0).complete();
    } else {
      _running--;
    }
  }
}
