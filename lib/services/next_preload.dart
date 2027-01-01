import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;

import '../core/request_cancellation.dart';
import '../core/track.dart';

/// Fetches the next song of the queue, or several, into temporary files while
/// the current one plays, so they start without loading. Only those files and
/// the one playing are kept.
class NextPreload {
  NextPreload(this._fetch, this._folder, {Future<bool> Function()? allowed, this.delay = const Duration(seconds: 3)})
      : _allowed = allowed ?? (() async => true);

  final Future<File> Function(Track, Directory, RequestCancellation) _fetch;
  final Future<Directory> Function() _folder;

  /// False where the network shouldn't be spent ahead of time.
  final Future<bool> Function() _allowed;

  /// The song that is starting gets the network to itself first.
  final Duration delay;

  /// Called when the file for a song is there.
  void Function(String id)? onReady;

  final _files = <String, ({File file, Directory folder})>{};
  var _wanted = const <({String id, Track track})>[];
  final _failed = <String>{};
  ({String id, RequestCancellation cancellation})? _running;

  /// The network was to be spared: asked again the next time.
  bool _again = false;
  Timer? _timer;
  Future<Directory>? _root;
  var _count = 0;

  String? fileFor(String id) {
    final file = _files[id]?.file;
    return file != null && file.existsSync() ? file.path : null;
  }

  /// [next] is the song to have ready, keyed by [id]; [current] is the one
  /// whose file must stay.
  void want(Track? next, {String? id, String? current}) =>
      wantAll([if (next != null && id != null) (id: id, track: next)], current: current);

  /// The songs to have ready, the soonest first: they are fetched one after
  /// another. The files of the [inUse] songs stay, wanted or not.
  void wantAll(List<({String id, Track track})> next, {String? current, Set<String> inUse = const {}}) {
    final ids = {for (final n in next) n.id};
    // A file the system has cleared away is fetched again.
    final gone = [for (final e in _files.entries) if (!e.value.file.existsSync()) e.key];
    for (final id in gone) {
      _delete(_files.remove(id)!.folder);
      _again = true;
    }
    for (final old in [..._files.keys]) {
      if (!ids.contains(old) && old != current && !inUse.contains(old)) _delete(_files.remove(old)!.folder);
    }
    if (!_again && listEquals([for (final w in _wanted) w.id], [for (final n in next) n.id])) return;
    _again = false;
    _wanted = next;
    _failed.removeWhere((id) => !ids.contains(id));
    _timer?.cancel();
    if (_running case final running?) {
      // Carried on with while it is still the soonest of those not here.
      if (_missing.firstOrNull?.id == running.id) return;
      running.cancellation.cancel();
      _running = null;
    }
    if (_missing.isEmpty) return;
    _timer = Timer(delay, () => unawaited(_loadMissing()));
  }

  Iterable<({String id, Track track})> get _missing =>
      _wanted.where((w) => !_files.containsKey(w.id) && !_failed.contains(w.id));

  Future<void> _loadMissing() async {
    while (_running == null && !_again) {
      final next = _missing.firstOrNull;
      if (next == null) return;
      final mine = _running = (id: next.id, cancellation: RequestCancellation());
      await _load(next.track, next.id, mine.cancellation);
      // Another one took over.
      if (!identical(_running?.cancellation, mine.cancellation)) return;
      _running = null;
    }
  }

  Future<void> _load(Track track, String id, RequestCancellation cancellation) async {
    Directory? own;
    try {
      if (!await _allowed()) {
        // Asked again when it is next wanted: you may be on Wi-Fi by then.
        if (identical(_running?.cancellation, cancellation)) _again = true;
        return;
      }
      if (cancellation.isCancelled) return;
      // What an earlier run of the app left behind goes first.
      final Directory root;
      try {
        root = await (_root ??= _folder().then((folder) async {
          if (await folder.exists()) await folder.delete(recursive: true);
          return folder.create(recursive: true);
        }));
      } catch (_) {
        // Tried again when the song is next asked for, not marked as failed.
        _root = null;
        if (identical(_running?.cancellation, cancellation)) _again = true;
        return;
      }
      own = await Directory(p.join(root.path, '${_count++}')).create(recursive: true);
      final file = await _fetch(track, own, cancellation);
      if (cancellation.isCancelled) return _delete(own);
      _files[id] = (file: file, folder: own);
      onReady?.call(id);
    } catch (error) {
      // It is streamed as before.
      if (own != null) _delete(own);
      if (!identical(_running?.cancellation, cancellation)) return;
      // A failed one isn't asked for again while it stays wanted; one stopped
      // for the network's sake is.
      cancellation.isCancelled ? _again = true : _failed.add(id);
    }
  }

  void _delete(Directory folder) {
    // A file still being read (Windows) goes the next time the app starts.
    folder.delete(recursive: true).then<void>((_) {}, onError: (Object _) {});
  }

  /// The size of the files here now.
  Future<int> size() async {
    var total = 0;
    for (final e in [..._files.values]) {
      try {
        total += await e.file.length();
      } on FileSystemException {
        // Cleared away by the system.
      }
    }
    return total;
  }

  /// Deletes what is loaded ahead, except the files of the [inUse] songs.
  void clear({Set<String> inUse = const {}}) {
    for (final id in [..._files.keys]) {
      if (!inUse.contains(id)) _delete(_files.remove(id)!.folder);
    }
  }

  void dispose() {
    _timer?.cancel();
    _running?.cancellation.cancel();
  }
}
