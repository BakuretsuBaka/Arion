import 'dart:async';
import 'dart:io';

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
  String? path;
  String? error;
  bool get done => path != null;
}

class DownloadService extends ChangeNotifier {
  DownloadService(this.resolver);
  final StreamResolver resolver;

  final Map<String, DownloadJob> jobs = {};

  /// Called with the folder after each finished download (to refresh the library).
  VoidCallback? onCompleted;

  /// Called with the track and the saved file path.
  void Function(Track track, String path)? onDownloaded;

  DownloadJob? jobFor(Track t) => jobs[t.id];

  void forget(Track t) {
    if (jobs.remove(t.id) != null) notifyListeners();
  }

  /// yt-dlp downloads are separate processes; run a few at a time.
  final _ytdlpSlots = _Slots(3);

  /// A file name (without extension) not yet used in [folder].
  static String _unique(String folder, Track t) {
    final name = _safe('${t.artist} - ${t.title}');
    bool taken(String n) => Directory(folder).listSync().any((e) => p.basenameWithoutExtension(e.path) == n);
    var candidate = name;
    for (var n = 2; taken(candidate); n++) {
      candidate = '$name ($n)';
    }
    return candidate;
  }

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
      if (StreamResolver.usesYtDlp(track)) {
        final path = await _ytdlpSlots.run(() => resolver.ytdlp
            .download(track.uri!.substring(StreamResolver.ytdlpScheme.length), folder, _unique(folder, track)));
        job
          ..progress = 1
          ..path = path;
        onDownloaded?.call(track, path);
        onCompleted?.call();
        notifyListeners();
        return;
      }
      final resolved = await resolver.resolve(track);
      final url = resolved.url;
      final ext = track.downloadExtension ?? p.extension(Uri.parse(url).path).replaceFirst('.', '');
      final name = _safe('${track.artist} - ${track.title}');
      var file = File(p.join(folder, '$name.$ext'));
      var n = 2;
      while (file.existsSync()) {
        file = File(p.join(folder, '$name ($n).$ext'));
        n++;
      }
      final req = http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = userAgent
        ..headers.addAll(resolved.headers ?? const {});
      final res = await http.Client().send(req);
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final total = res.contentLength ?? 0;
      final part = File('${file.path}.part');
      final sink = part.openWrite();
      var received = 0;
      var lastNotify = DateTime.now();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && DateTime.now().difference(lastNotify).inMilliseconds > 150) {
          job.progress = received / total;
          lastNotify = DateTime.now();
          notifyListeners();
        }
      }
      await sink.close();
      await part.rename(file.path);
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
}

class _Slots {
  _Slots(this.max);
  final int max;
  int _running = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= max) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    _running++;
    try {
      return await task();
    } finally {
      _running--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
    }
  }
}
