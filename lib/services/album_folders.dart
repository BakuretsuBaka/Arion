import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'lrc_files.dart';

import '../core/track.dart';
import 'downloads.dart';
import 'user_library.dart';

/// The downloads of an album you saved (♡) live in a folder named after it,
/// and move back out when you remove it. Only files Arion downloaded into its
/// download folder are ever moved.
class AlbumFolders {
  AlbumFolders(this.user, {required this.root, this.busy, this.onMoved});

  final UserLibrary user;
  final String Function() root;

  /// A song that shouldn't be moved right now (the one playing).
  final bool Function(String trackId)? busy;

  /// Called with the new paths after files moved.
  final Future<void> Function(List<String> paths)? onMoved;

  /// Something was left for later because it was busy or locked.
  bool pending = false;

  final _held = <String>[];

  /// Runs [write] on a song's file, which stays where it is meanwhile.
  Future<void> hold(String trackId, Future<void> Function() write) async {
    _held.add(trackId);
    try {
      // A pass under way may be moving it.
      await _running;
      await write();
    } finally {
      _held.remove(trackId);
      if (pending) schedule();
    }
  }

  bool _busy(String id) => _held.contains(id) || busy?.call(id) == true;

  Timer? _timer;
  Future<void>? _running;
  bool _again = false;

  Object? _sorted;

  /// The library says something changed: sorts only if that was its songs or
  /// downloads, not what was played last.
  void libraryChanged() {
    final now = (user.tracksRevision, user.downloadsRevision, root());
    if (now == _sorted && !pending) return;
    _sorted = now;
    schedule();
  }

  /// Sorts soon; many changes in a row make one pass.
  void schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 600), () => unawaited(sort()));
  }

  void dispose() => _timer?.cancel();

  Future<void> sort() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = () async {
      do {
        _again = false;
        await _pass();
      } while (_again);
    }().whenComplete(() => _running = null);
  }

  /// A name every system accepts for a folder; empty if nothing is left.
  static String safeName(String name) {
    var safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    safe = DownloadService.fitName(String.fromCharCodes(safe.runes.take(100)));
    // Windows refuses trailing dots and spaces; a leading dot hides a folder.
    safe = safe.replaceAll(RegExp(r'[. ]+$'), '').replaceFirst(RegExp(r'^\.+'), '_').trim();
    // Windows keeps these names for devices.
    if (RegExp(r'^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\.|$)', caseSensitive: false).hasMatch(safe)) safe = '_$safe';
    return safe;
  }

  /// Which folder each song of a saved album belongs in. Albums that share a
  /// name are told apart by artist; the one saved first keeps the plain name.
  static Map<String, String> folderNames(Iterable<Playlist> albums, Track? Function(String id) track) {
    final out = <String, String>{};
    final taken = <String>{};
    final oldestFirst = albums.toList()..sort((a, b) => a.created.compareTo(b.created));
    for (final album in oldestFirst) {
      final base = safeName(album.name);
      if (base.isEmpty || album.trackIds.isEmpty) continue;
      var name = base;
      if (taken.contains(name.toLowerCase())) {
        final artist = safeName(Track.primaryArtist(track(album.trackIds.first)?.artist ?? ''));
        final withArtist = artist.isEmpty ? base : '$base ($artist)';
        name = withArtist;
        for (var n = 2; taken.contains(name.toLowerCase()); n++) {
          name = '$withArtist $n';
        }
      }
      taken.add(name.toLowerCase());
      for (final id in album.trackIds) {
        out.putIfAbsent(id, () => name);
      }
    }
    return out;
  }

  Future<void> _pass() async {
    pending = false;
    final top = p.normalize(p.absolute(root()));
    final merged = await user.mergeDownloads(busy: _busy);
    pending = merged.waiting;
    final folders = folderNames(user.savedAlbums, user.stored);
    final moved = <String>[];
    // Copies of a song can share one file; it goes where any of them belongs.
    final files = <String, List<String>>{};
    for (final MapEntry(key: id, value: path) in user.downloadEntries) {
      files.putIfAbsent(path, () => []).add(id);
    }
    final plan = <({String path, String to, List<String> ids})>[];
    final taken = <String>{};
    for (final MapEntry(key: path, value: ids) in files.entries) {
      final from = p.dirname(p.normalize(p.absolute(path)));
      // Only the download folder itself and the folders directly in it.
      if (!p.equals(from, top) && !p.equals(p.dirname(from), top)) continue;
      final name = ids.map((id) => folders[id]).nonNulls.firstOrNull;
      final to = name == null ? top : p.join(top, name);
      if (p.equals(from, to)) continue;
      if (ids.any(_busy)) {
        pending = true;
        continue;
      }
      try {
        if (!await File(path).exists()) continue;
        final base = p.basenameWithoutExtension(path), extension = p.extension(path);
        var destination = p.join(to, '$base$extension');
        for (var n = 2; taken.contains(destination.toLowerCase()) || await File(destination).exists(); n++) {
          destination = p.join(to, '$base ($n)$extension');
        }
        taken.add(destination.toLowerCase());
        plan.add((path: path, to: destination, ids: ids));
      } on FileSystemException {
        pending = true;
      }
    }
    // Written down before anything moves.
    if (plan.isNotEmpty && !await user.planMoves({for (final m in plan) m.path: m.to})) {
      pending = true;
      plan.clear();
    }
    for (final (:path, :to, :ids) in plan) {
      final from = p.dirname(p.normalize(p.absolute(path)));
      // It may have started playing meanwhile.
      if (ids.any(_busy) || File(to).existsSync()) {
        pending = true;
        continue;
      }
      try {
        await Directory(p.dirname(to)).create(recursive: true);
        // Removed meanwhile, and its file with it.
        if (!user.downloadedPaths.contains(path)) {
          await removeIfEmpty(p.dirname(to));
          continue;
        }
        await File(path).rename(to);
        moveLrc(path, to);
        if (user.moveDownload(path, to)) moved.add(to);
        if (!p.equals(from, top)) await removeIfEmpty(from);
      } on FileSystemException catch (error) {
        // In use (Windows) or not writable: try again another time.
        pending = true;
        debugPrint('Could not move a download: ${error.osError?.errorCode}');
      }
    }
    if (moved.isNotEmpty) await user.flush();
    await user.endMoves();
    if (moved.isEmpty && !merged.removed) return;
    await user.flush();
    await onMoved?.call(moved);
  }

  /// Deletes [folder] if nothing but the system's own clutter is left in it.
  static Future<void> removeIfEmpty(String folder) async {
    try {
      final left = await Directory(folder).list(followLinks: false).toList();
      if (left.any((e) => e is! File || !const {'.DS_Store', 'Thumbs.db', 'desktop.ini'}.contains(p.basename(e.path)))) return;
      for (final file in left) {
        await file.delete();
      }
      await Directory(folder).delete();
    } on FileSystemException {
      // It stays; an empty folder does no harm.
    }
  }
}
