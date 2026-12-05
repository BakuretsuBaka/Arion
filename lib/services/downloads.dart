import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../core/track.dart';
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
  final Map<String, DownloadJob> jobs = {};

  /// Called with the folder after each finished download (to refresh the library).
  VoidCallback? onCompleted;

  /// Called with the track and the saved file path.
  void Function(Track track, String path)? onDownloaded;

  DownloadJob? jobFor(Track t) => jobs[t.id];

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
      final ext = track.downloadExtension ?? p.extension(Uri.parse(track.uri!).path).replaceFirst('.', '');
      final name = _safe('${track.artist} - ${track.title}');
      var file = File(p.join(folder, '$name.$ext'));
      var n = 2;
      while (file.existsSync()) {
        file = File(p.join(folder, '$name ($n).$ext'));
        n++;
      }
      final req = http.Request('GET', Uri.parse(track.uri!))..headers['User-Agent'] = userAgent;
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
