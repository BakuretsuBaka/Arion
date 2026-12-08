import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sources/youtube_music.dart';
import 'snapshot_writer.dart';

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
  final _queue = Queue<String>();
  int _running = 0;
  Timer? _saveTimer;
  final _writer = SnapshotWriter();
  bool _ready = false;
  bool _disposed = false;

  static String _key(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  File get _index => File(p.join(_dir!.path, 'index.json'));

  Future<void> load() async {
    try {
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'artist_images'));
      await dir.create(recursive: true);
      _dir = dir;
    } catch (_) {
      return;
    }
    try {
      final j = await readJsonMap(_index);
      (j['files'] as Map).forEach((k, v) => _files['$k'] = '$v');
      (j['checked'] as Map).forEach((k, v) => _checked['$k'] = DateTime.fromMillisecondsSinceEpoch(v as int));
    } catch (_) {
      // First run.
    }
    if (_disposed) return;
    _ready = true;
    notifyListeners();
    _pump();
  }

  bool _offline = false;
  bool get offline => _offline;
  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (!value) _pump();
  }

  /// The cached photo for [name], or null (a lookup starts if there is none yet).

  String? cachedPathFor(String name) {
    final file = _files[_key(name)];
    return _dir == null || file == null || file.isEmpty ? null : p.join(_dir!.path, file);
  }

  String? pathFor(String name) {
    if (_disposed || name.isEmpty || name == 'Unknown artist') return null;
    final key = _key(name);
    final cached = cachedPathFor(name);
    if (cached != null) return cached;
    final checked = _checked[key];
    final fresh = checked != null && DateTime.now().difference(checked) < const Duration(days: 7);
    if (!offline && !fresh && _pending.add(key)) {
      _queue.add(name);
      _pump();
    }
    return null;
  }

  void _pump() {
    while (!_disposed && _ready && !offline && _running < 3 && _queue.isNotEmpty) {
      final name = _queue.removeFirst();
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
      final checked = _checked[key];
      if (checked != null && DateTime.now().difference(checked) < const Duration(days: 7)) return;
      final url = await youtube.artistImage(name);
      var file = '';
      if (offline) return;
      if (url != null) {
        final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          file = '${sha256.convert(utf8.encode(key))}.jpg';
          await File(p.join(_dir!.path, file)).writeAsBytes(res.bodyBytes);
        }
      }
      _files[key] = file;
      _checked[key] = DateTime.now();
      if (_disposed) return;
      _saveTimer ??= Timer(const Duration(milliseconds: 350), _save);
      if (file.isNotEmpty) notifyListeners();
    } catch (_) {
      // offline or blocked: try again on a later launch
    } finally {
      _pending.remove(key);
    }
  }

  void _save() {
    _saveTimer = null;
    _writer.saveJson(_index, {
      'files': Map.of(_files),
      'checked': {for (final e in _checked.entries) e.key: e.value.millisecondsSinceEpoch},
    }, background: _files.length > 200);
  }

  /// Writes a pending index save now (before quitting).
  Future<void> flush() async {
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _save();
    }
    await _writer.idle;
  }

  @override
  void dispose() {
    _disposed = true;
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _save();
    }
    super.dispose();
  }
}
