import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/track.dart';
import 'downloads.dart';
import 'library.dart';
import 'user_library.dart';

/// Songs that are files, in a Jam. One that arrives from someone else is only
/// here for the Jam; like it (or put it in a playlist) and it is yours.
class JamFiles {
  JamFiles({
    required this.user,
    required this.library,
    required this.temporary,
    required this.keepIn,
    required this.folders,
    this.onKept,
  }) {
    user.addListener(_keepWanted);
  }

  final UserLibrary user;
  final LibraryService library;

  /// Where songs from others wait until the Jam is over.
  final Directory temporary;

  /// Where the ones you keep go.
  final String Function() keepIn;

  /// Your music folders, to read again after keeping a song.
  final List<String> Function() folders;

  /// A song you kept now lives somewhere else.
  final void Function(String oldId, Track kept)? onKept;

  static const maxBytes = 200 * 1024 * 1024;

  /// The temporary songs, by id.
  final _waiting = <String, Track>{};
  Future<void>? _keeping;
  bool _again = false;

  /// Your own files matching [query].
  List<Track> search(String query, {int limit = 20}) =>
      library.search(query).where((t) => t.isLocal && t.path != null).take(limit).toList();

  /// A file name from the other side, made harmless; null if it isn't audio.
  static String? safeName(String name) {
    var safe = name.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_').trim();
    safe = safe.replaceFirst(RegExp(r'^\.+'), '');
    final extension = p.extension(safe).toLowerCase();
    if (!audioExtensions.contains(extension)) return null;
    var base = p.basenameWithoutExtension(safe);
    base = DownloadService.fitName(String.fromCharCodes(base.runes.take(100)));
    return base.isEmpty ? null : '$base$extension';
  }

  static File _unused(String folder, String name) {
    var file = File(p.join(folder, name));
    for (var n = 2; file.existsSync(); n++) {
      file = File(p.join(folder, '${p.basenameWithoutExtension(name)} ($n)${p.extension(name)}'));
    }
    return file;
  }

  /// A file nothing else writes to. It gets its real name in one step with
  /// [_unused], so no two songs can take the same.
  static File _staging(String folder) =>
      File(p.join(folder, '.${Random.secure().nextInt(1 << 32).toRadixString(16)}-${_staged++}.part'));
  static int _staged = 0;

  /// Writes what arrives to a file in [folder]; null if it isn't a song.
  Future<Track?> _write(Stream<List<int>> bytes, String folder, String name) async {
    Directory(folder).createSync(recursive: true);
    // Two songs can arrive at once under one name: each has its own file until
    // it is whole.
    final part = _staging(folder);
    final sink = part.openWrite();
    var length = 0;
    try {
      await for (final chunk in bytes.timeout(const Duration(seconds: 30))) {
        length += chunk.length;
        if (length > maxBytes) throw const FileSystemException('Too large');
        sink.add(chunk);
      }
      await sink.close();
      final file = _unused(folder, name);
      part.renameSync(file.path);
      final track = await library.readOpenedFile(file.path);
      if (track == null) file.deleteSync();
      return track;
    } catch (_) {
      await sink.close().catchError((_) {});
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }
  }

  /// A song someone sent into your Jam.
  Future<Track?> receive(Stream<List<int>> bytes, String name) async {
    final random = Random.secure().nextInt(1 << 32).toRadixString(16);
    final track = await _write(bytes, p.join(temporary.path, random), name);
    if (track != null) _waiting[track.id] = track;
    return track;
  }

  /// A song you want to keep from someone else's Jam.
  Future<Track?> save(Stream<List<int>> bytes, String name) async {
    final track = await _write(bytes, keepIn(), name);
    if (track != null) unawaited(library.scan(folders()));
    return track;
  }

  /// Copies what you liked or added; whoever asks waits for the copying that
  /// is already going, then for one more round for what came in meanwhile.
  Future<void> _keepWanted() {
    final running = _keeping;
    if (running != null) {
      _again = true;
      return running;
    }
    return _keeping = _keepAll().whenComplete(() => _keeping = null);
  }

  Future<void> _keepAll() async {
    do {
      _again = false;
      await _keepRound();
    } while (_again);
  }

  Future<void> _keepRound() async {
    {
      for (final track in _waiting.values.toList()) {
        if (!user.uses(track.id)) continue;
        try {
          Directory(keepIn()).createSync(recursive: true);
          final name = p.basename(track.path!), part = _staging(keepIn());
          final File kept;
          try {
            await File(track.path!).copy(part.path);
            kept = _unused(keepIn(), name);
            part.renameSync(kept.path);
          } on FileSystemException {
            if (part.existsSync()) part.deleteSync();
            rethrow;
          }
          final next = await library.readOpenedFile(kept.path);
          if (next == null) {
            kept.deleteSync();
            continue;
          }
          _waiting.remove(track.id);
          user.replaceTrack(track.id, next);
          onKept?.call(track.id, next);
          unawaited(library.scan(folders()));
          _delete(track.path!);
        } on FileSystemException catch (error) {
          debugPrint('Could not keep a song: ${error.osError?.errorCode}');
        }
      }
    }
  }

  void _delete(String path) {
    try {
      File(path).parent.deleteSync(recursive: true);
    } on FileSystemException {
      // In use: it goes when Arion starts next.
    }
  }

  /// The Jam is over (or Arion starts again): what you didn't keep goes.
  /// The song [playing] stays until next time.
  Future<void> clear({String? playing}) async {
    await _keepWanted();
    if (!temporary.existsSync()) return;
    for (final folder in temporary.listSync().whereType<Directory>()) {
      for (final file in folder.listSync().whereType<File>()) {
        final id = 'local:${file.path}';
        if (id == playing) continue;
        // A song you wanted that could not be copied stays rather than go.
        if (user.uses(id)) continue;
        _waiting.remove(id);
        user.forgetPlayed(id);
        _delete(file.path);
      }
    }
  }
}
