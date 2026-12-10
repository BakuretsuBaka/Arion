import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/external_track.dart';
import '../core/track.dart';
import 'player.dart';
import 'settings.dart';
import 'snapshot_writer.dart';

/// What you played and when, kept on this device only, and only while you
/// have it switched on. Smart playlists are made from it.
class ListeningHistory extends ChangeNotifier {
  ListeningHistory._(this._file);

  static const _keptFor = Duration(days: 365);
  static const _maxPlays = 20000;
  static const smartSize = 30;

  final File _file;
  final _writer = SnapshotWriter();
  final _tracks = <String, Track>{};

  /// Oldest first.
  final _plays = <(String, int)>[];

  bool get isEmpty => _plays.isEmpty;
  int get length => _plays.length;

  static Future<ListeningHistory> load(File file) async {
    final history = ListeningHistory._(file);
    try {
      if (await file.exists()) history._add(await readJsonMap(file));
    } catch (e) {
      debugPrint('Could not read the listening history: $e');
    }
    return history;
  }

  void record(Track song, [DateTime? at]) {
    _tracks[song.id] = song;
    _plays.add((song.id, (at ?? DateTime.now()).millisecondsSinceEpoch));
    _trim(at ?? DateTime.now());
    _save();
  }

  void clear() {
    _tracks.clear();
    _plays.clear();
    _save();
  }

  /// For a backup. Local files are left out: they only exist here.
  Map<String, dynamic> toBackup() => {
    'tracks': {
      for (final t in _tracks.values)
        if (!t.isLocal) t.id: t.toJson()..remove('path'),
    },
    'plays': [
      for (final (id, at) in _plays)
        if (_tracks[id]?.isLocal == false) [id, at],
    ],
  };

  /// Adds a backup's plays to what is here. A backup can come from anywhere,
  /// so its songs are checked like any other imported song.
  void merge(Map<String, dynamic> j) {
    _add(j, external: true);
    _trim(DateTime.now());
    _save();
  }

  void _add(Map<String, dynamic> j, {bool external = false}) {
    if (j['tracks'] case final Map<dynamic, dynamic> tracks) {
      for (final MapEntry(:key, :value) in tracks.entries) {
        try {
          final t = external ? trackFromExternalJson(value) : Track.fromJson((value as Map).cast());
          if (t != null && t.id == key) _tracks.putIfAbsent(t.id, () => t);
        } catch (_) {
          // One damaged entry doesn't cost the rest.
        }
      }
    }
    if (j['plays'] case final List<dynamic> plays) {
      final known = _plays.toSet();
      for (final play in plays) {
        if (play case [final String id, final int at] when _tracks.containsKey(id) && !known.contains((id, at))) {
          _plays.add((id, at));
        }
      }
      _plays.sort((a, b) => a.$2.compareTo(b.$2));
    }
  }

  void _trim(DateTime now) {
    final oldest = now.subtract(_keptFor).millisecondsSinceEpoch;
    var drop = _plays.indexWhere((p) => p.$2 >= oldest);
    if (drop < 0) drop = _plays.length;
    if (_plays.length - drop > _maxPlays) drop = _plays.length - _maxPlays;
    if (drop == 0) return;
    _plays.removeRange(0, drop);
    final used = {for (final p in _plays) p.$1};
    _tracks.removeWhere((id, _) => !used.contains(id));
  }

  void _save() {
    notifyListeners();
    _writer.saveLatestJson(_file, {
      'tracks': {for (final t in _tracks.values) t.id: t.toJson()},
      'plays': [for (final (id, at) in _plays) [id, at]],
    }, background: _plays.length > 500);
  }

  Future<void> flush() => _writer.idle;

  /// Played most in the last 30 days.
  List<Track> onRepeat([DateTime? now]) {
    final from = (now ?? DateTime.now()).subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    return _top(_count((at) => at >= from), atLeast: 2);
  }

  /// Played a lot before, not at all in the last 30 days.
  List<Track> repeatRewind([DateTime? now]) {
    final from = (now ?? DateTime.now()).subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    final recent = {for (final (id, at) in _plays) if (at >= from) id};
    return _top(_count((at) => at < from)..removeWhere((id, _) => recent.contains(id)), atLeast: 3);
  }

  /// id → (plays, latest).
  Map<String, (int, int)> _count(bool Function(int at) counts) {
    final out = <String, (int, int)>{};
    for (final (id, at) in _plays) {
      if (counts(at)) out[id] = ((out[id]?.$1 ?? 0) + 1, at);
    }
    return out;
  }

  List<Track> _top(Map<String, (int, int)> counts, {required int atLeast}) {
    final ids = [for (final e in counts.entries) if (e.value.$1 >= atLeast) e.key]
      ..sort((a, b) {
        final byPlays = counts[b]!.$1.compareTo(counts[a]!.$1);
        return byPlays != 0 ? byPlays : counts[b]!.$2.compareTo(counts[a]!.$2);
      });
    return [for (final id in ids.take(smartSize)) _tracks[id]!];
  }
}

/// Counts a song as played once you have heard 30 seconds of it, or half of a
/// short one. Skipping around doesn't count as listening.
class PlayCounter {
  PlayCounter(this.player, this.settings, this.history) {
    player.positionListenable.addListener(_tick);
  }

  final PlayerService player;
  final SettingsService settings;
  final ListeningHistory history;

  String? _id;
  Duration _last = Duration.zero, _heard = Duration.zero;
  bool _counted = false;

  void _tick() {
    final song = player.current, at = player.position;
    if (song == null) return;
    // Another song, or the same one from the start again (repeat one).
    if (song.id != _id || (_counted && at < const Duration(seconds: 2) && at < _last)) {
      _id = song.id;
      _heard = Duration.zero;
      _counted = false;
      _last = at;
      return;
    }
    final step = at - _last;
    _last = at;
    if (!player.playing || step <= Duration.zero || step > const Duration(seconds: 2)) return;
    _heard += step;
    var needed = const Duration(seconds: 30);
    if (player.duration > Duration.zero && player.duration ~/ 2 < needed) needed = player.duration ~/ 2;
    if (_counted || _heard < needed) return;
    _counted = true;
    if (settings.recordHistory && !song.isRadio && !song.isPodcast) history.record(song);
  }

  void dispose() => player.positionListenable.removeListener(_tick);
}
