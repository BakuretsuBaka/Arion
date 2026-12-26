import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/request_cancellation.dart';
import '../core/track.dart';

/// Fetches the next song of the queue into a temporary file while the current
/// one plays, so it starts without loading. Only that file and the one playing
/// are kept.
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
  String? _wanted;
  RequestCancellation? _running;
  Timer? _timer;
  Future<Directory>? _root;
  var _count = 0;

  String? fileFor(String id) {
    final file = _files[id]?.file;
    return file != null && file.existsSync() ? file.path : null;
  }

  /// [next] is the song to have ready, keyed by [id]; [current] is the one
  /// whose file must stay.
  void want(Track? next, {String? id, String? current}) {
    for (final old in [..._files.keys]) {
      if (old != id && old != current) _delete(_files.remove(old)!.folder);
    }
    if (id == _wanted) return;
    _wanted = id;
    _timer?.cancel();
    _running?.cancel();
    _running = null;
    if (next == null || id == null || _files.containsKey(id)) return;
    _timer = Timer(delay, () => unawaited(_load(next, id)));
  }

  Future<void> _load(Track track, String id) async {
    final cancellation = _running = RequestCancellation();
    Directory? own;
    try {
      if (!await _allowed()) {
        // Asked again when it is next wanted: you may be on Wi-Fi by then.
        if (identical(_running, cancellation)) _wanted = null;
        return;
      }
      if (cancellation.isCancelled) return;
      // What an earlier run of the app left behind goes first.
      final root = await (_root ??= _folder().then((folder) async {
        if (await folder.exists()) await folder.delete(recursive: true);
        return folder.create(recursive: true);
      }));
      own = await Directory(p.join(root.path, '${_count++}')).create(recursive: true);
      final file = await _fetch(track, own, cancellation);
      if (cancellation.isCancelled) return _delete(own);
      _files[id] = (file: file, folder: own);
      onReady?.call(id);
    } catch (error) {
      // It is streamed as before.
      if (own != null) _delete(own);
      // A failed one isn't asked for again while it stays next; one stopped
      // for the network's sake is.
      if (identical(_running, cancellation) && cancellation.isCancelled) _wanted = null;
    }
  }

  void _delete(Directory folder) {
    // A file still being read (Windows) goes the next time the app starts.
    folder.delete(recursive: true).then<void>((_) {}, onError: (Object _) {});
  }

  void dispose() {
    _timer?.cancel();
    _running?.cancel();
  }
}
