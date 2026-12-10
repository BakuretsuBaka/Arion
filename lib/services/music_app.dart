import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'mp4_defragment.dart';
import 'settings.dart';

/// Hands downloads to Apple's Music app on a Mac. Music watches an
/// "Automatically Add to Music" folder and moves what lands there into its
/// library. A clone is put there: it shares its data with Arion's file, so it
/// takes next to no extra space.
class MusicApp {
  MusicApp(this.settings, {String? home, Future<bool> Function(String from, String to)? clone})
    : _home = home ?? Platform.environment['HOME'] ?? '',
      _clone = clone ?? _systemClone;

  final SettingsService settings;
  final String _home;
  final Future<bool> Function(String from, String to) _clone;
  Future<void> _queue = Future.value();

  /// What the Music app can play.
  static const _types = {'.mp3', '.m4a', '.aac', '.wav', '.aif', '.aiff', '.mp4'};

  /// Where Music (or a library carried over from iTunes) watches, if it does.
  String? get folder {
    for (final library in const ['Music/Music/Media.localized', 'Music/Music/Media', 'Music/iTunes/iTunes Media']) {
      for (final name in const ['Automatically Add to Music.localized', 'Automatically Add to Music']) {
        final path = p.joinAll([_home, ...library.split('/'), name]);
        if (Directory(path).existsSync()) return path;
      }
    }
    return null;
  }

  /// Adds the downloads Music doesn't have from Arion yet, one at a time.
  /// Returns how many were added.
  Future<int> add(Iterable<(String id, String path)> songs) {
    final list = songs.toList();
    final result = _queue.then((_) => _add(list));
    _queue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<int> _add(List<(String, String)> songs) async {
    final inbox = folder;
    if (inbox == null) return 0;
    final known = settings.addedToMusic;
    var added = 0;
    for (final (id, path) in songs) {
      var extension = p.extension(path).toLowerCase();
      if (known.contains(id) || !_types.contains(extension)) continue;
      // Music would file an .mp4 under films.
      if (extension == '.mp4') extension = '.m4a';
      try {
        if (!await File(path).exists()) continue;
        final base = p.basenameWithoutExtension(path);
        var to = p.join(inbox, '$base$extension');
        for (var n = 2; await File(to).exists(); n++) {
          to = p.join(inbox, '$base ($n)$extension');
        }
        // Hidden until complete, so Music never picks up half a file.
        final part = p.join(inbox, '.${p.basename(to)}.part');
        // Music can't use a file saved in pieces: it gets a converted copy.
        if (!await defragmentMp4(path, to: part) && !await _clone(path, part)) await File(path).copy(part);
        await File(part).rename(to);
        known.add(id);
        added++;
        if (added % 25 == 0) settings.addedToMusic = known;
      } on FileSystemException catch (error) {
        debugPrint('Could not add a song to Music: ${error.osError?.errorCode}');
      }
    }
    if (added > 0) settings.addedToMusic = known;
    return added;
  }

  /// `cp -c` clones on the same APFS drive; elsewhere a plain copy is made.
  static Future<bool> _systemClone(String from, String to) async =>
      Platform.isMacOS && (await Process.run('/bin/cp', ['-c', from, to])).exitCode == 0;
}
