import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sources/youtube_music.dart';

/// Artist photos from YouTube Music, saved to disk so they still show offline.
///
/// [pathFor] answers from the disk cache right away and looks up missing
/// photos in the background (a few at a time); listeners are notified as they
/// arrive. Artists without a photo are remembered for a week.
class ArtistImageService extends ChangeNotifier {
  ArtistImageService(this.youtube);
  final YouTubeMusicSource youtube;

  Directory? _dir;
  final Map<String, String> _files = {}; // key -> file name ('' = no photo)
  final Map<String, DateTime> _checked = {};
  final Set<String> _pending = {};
  final List<String> _queue = [];
  int _running = 0;
  Future<void> _saving = Future.value();

  static String _key(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  File get _index => File(p.join(_dir!.path, 'index.json'));

  Future<void> load() async {
    _dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'artist_images'));
    await _dir!.create(recursive: true);
    try {
      final j = jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
      (j['files'] as Map).forEach((k, v) => _files['$k'] = '$v');
      (j['checked'] as Map).forEach((k, v) => _checked['$k'] = DateTime.fromMillisecondsSinceEpoch(v as int));
    } catch (_) {
      // first run
    }
  }

  bool offline = false;

  /// The cached photo for [name], or null (a lookup starts if there is none yet).

  String? pathFor(String name) {
    if (_dir == null || name.isEmpty || name == 'Unknown artist') return null;
    final key = _key(name);
    final file = _files[key];
    if (file != null && file.isNotEmpty) {
      final path = p.join(_dir!.path, file);
      if (File(path).existsSync()) return path;
    }
    final checked = _checked[key];
    final fresh = checked != null && DateTime.now().difference(checked) < const Duration(days: 7);
    if (!offline && !fresh && _pending.add(key)) {
      _queue.add(name);
      _pump();
    }
    return null;
  }

  void _pump() {
    while (!offline && _running < 3 && _queue.isNotEmpty) {
      final name = _queue.removeAt(0);
      _running++;
      _fetch(name).whenComplete(() {
        _running--;
        _pump();
      });
    }
  }

  Future<void> _fetch(String name) async {
    final key = _key(name);
    try {
      final url = await youtube.artistImage(name);
      var file = '';
      if (offline) return;
      if (url != null) {
        final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          file = '${key.hashCode.toUnsigned(32).toRadixString(16)}_${key.length}.jpg';
          await File(p.join(_dir!.path, file)).writeAsBytes(res.bodyBytes);
        }
      }
      _files[key] = file;
      _checked[key] = DateTime.now();
      // One write at a time.
      _saving = _saving.then((_) => _index.writeAsString(jsonEncode({
            'files': _files,
            'checked': {for (final e in _checked.entries) e.key: e.value.millisecondsSinceEpoch},
          })));
      await _saving;
      if (file.isNotEmpty) notifyListeners();
    } catch (_) {
      // offline or blocked: try again on a later launch
    } finally {
      _pending.remove(key);
    }
  }
}
