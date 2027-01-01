import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/external_track.dart';
import '../core/track.dart';
import '../sources/podcasts.dart';
import 'snapshot_writer.dart';

/// The podcasts you follow, where you stopped in each episode, and which ones
/// you've finished. Kept in one small file next to the rest of Arion's data.
class PodcastLibrary extends ChangeNotifier {
  PodcastLibrary(this._file, {SnapshotWriter? writer}) : _writer = writer ?? SnapshotWriter();

  final File _file;
  final SnapshotWriter _writer;

  final _shows = <PodcastShow>[];
  // Oldest first, so the oldest can be dropped when there are too many.
  final _positions = <String, int>{};
  final _played = <String>{};
  // The episodes behind _positions, for "Continue listening".
  final _started = <String, Map<String, dynamic>>{};
  final _lastSaved = <String, int>{};
  // Followed shows whose newest episode is downloaded by itself.
  final _auto = <String>{};

  /// Positions kept at most; older ones are forgotten.
  static const maxPositions = 1000;
  static const maxPlayed = 5000;

  /// An episode within this long of its end counts as finished.
  static const finishedWithin = Duration(seconds: 30);

  /// Playback before this isn't kept: a restarted episode shouldn't wipe where
  /// you were.
  static const _minimum = Duration(seconds: 5);
  static const _saveEvery = Duration(seconds: 5);

  static Future<PodcastLibrary> load(Directory directory) async {
    final library = PodcastLibrary(File('${directory.path}${Platform.pathSeparator}podcasts.json'));
    try {
      final json = jsonDecode(savedText(await library._file.readAsString()));
      if (json is Map) {
        for (final s in json['shows'] as List? ?? const []) {
          if (PodcastShow.fromJson(s) case final show?) library._shows.add(show);
        }
        final positions = json['positions'];
        if (positions is Map) {
          for (final e in positions.entries) {
            if (e.key is String && e.value is int && (e.value as int) > 0) library._positions[e.key as String] = e.value as int;
          }
        }
        final started = json['started'];
        if (started is Map) {
          for (final e in started.entries) {
            if (e.key is String && e.value is Map && library._positions.containsKey(e.key)) {
              library._started[e.key as String] = (e.value as Map).cast<String, dynamic>();
            }
          }
        }
        for (final url in json['auto'] as List? ?? const []) {
          if (url is String) library._auto.add(url);
        }
        for (final id in json['played'] as List? ?? const []) {
          if (id is String) library._played.add(id);
        }
      }
    } on Object {
      // No file yet, or one that can't be read: start empty.
      await setAsideDamaged(library._file);
    }
    return library;
  }

  List<PodcastShow> get shows => List.unmodifiable(_shows);

  /// For sync between devices: what you follow, where you are, what's heard.
  Map<String, Object?> syncState() => {
    for (final s in _shows) 'show:${s.feedUrl}': s.toJson(),
    for (final MapEntry(:key, :value) in _positions.entries) 'pos:$key': {'ms': value, 'track': _started[key]},
    for (final id in _played) 'heard:$id': true,
  };

  /// Adds what a backup has to what is here; nothing here is changed. The
  /// backup is a file from anywhere, so episodes are checked.
  void restore(Object? backup) {
    if (backup is! Map) return;
    final current = syncState();
    final added = <String, Object?>{};
    for (final MapEntry(:key, :value) in backup.entries.toList().reversed) {
      if (key is! String || current.containsKey(key)) continue;
      // Where you are and having heard it are one state: what is here stays.
      final episode = key.substring(key.indexOf(':') + 1);
      if (!key.startsWith('show:') && (current.containsKey('pos:$episode') || current.containsKey('heard:$episode'))) continue;
      if (key.startsWith('show:')) {
        if (PodcastShow.fromJson(value) case final show? when 'show:${show.feedUrl}' == key) added[key] = value;
      } else if (key.startsWith('heard:') && value == true) {
        added[key] = true;
      } else if (key.startsWith('pos:') && value is Map && value['ms'] is int) {
        added[key] = {'ms': value['ms'], 'track': trackFromExternalJson(value['track'])?.toJson()};
      }
    }
    applySync(current, {...current, ...added});
  }

  void applySync(Map<String, Object?> before, Map<String, Object?> after) {
    var changed = false;
    for (final key in {...before.keys, ...after.keys}) {
      final value = after[key];
      if (jsonEncode(before[key]) == jsonEncode(value)) continue;
      final colon = key.indexOf(':');
      final id = key.substring(colon + 1);
      switch (key.substring(0, colon)) {
        case 'show':
          _shows.removeWhere((s) => s.feedUrl == id);
          if (PodcastShow.fromJson(value) case final show?) _shows.insert(0, show);
          if (value == null) _auto.remove(id);
        case 'pos':
          _positions.remove(id);
          _started.remove(id);
          _lastSaved.remove(id);
          if (value case {'ms': final int ms}) {
            _positions[id] = ms;
            if (value['track'] case final Map track) _started[id] = track.cast();
          }
        case 'heard':
          value == true ? _played.add(id) : _played.remove(id);
        default:
          continue;
      }
      changed = true;
    }
    if (_finishedIsDone()) changed = true;
    if (changed) _changed();
  }

  /// A heard episode has no place to resume from. Two devices, or an old
  /// backup, could say both.
  bool _finishedIsDone() {
    final both = [for (final id in _positions.keys) if (_played.contains(id)) id];
    for (final id in both) {
      _positions.remove(id);
      _started.remove(id);
    }
    return both.isNotEmpty;
  }

  bool isFollowing(String feedUrl) => _shows.any((s) => s.feedUrl == feedUrl);

  void follow(PodcastShow show) {
    if (isFollowing(show.feedUrl)) return;
    _shows.insert(0, show);
    _changed();
  }

  void unfollow(String feedUrl) {
    if (_shows.any((s) => s.feedUrl == feedUrl)) {
      _shows.removeWhere((s) => s.feedUrl == feedUrl);
      _auto.remove(feedUrl);
      _changed();
    }
  }

  bool autoDownloads(String feedUrl) => _auto.contains(feedUrl);

  Set<String> get autoDownloadFeeds => Set.of(_auto);

  void setAutoDownload(String feedUrl, bool on) {
    if (on ? isFollowing(feedUrl) && _auto.add(feedUrl) : _auto.remove(feedUrl)) _changed();
  }

  Duration? positionOf(Track t) {
    final ms = _positions[t.id];
    return ms == null ? null : Duration(milliseconds: ms);
  }

  bool isPlayed(Track t) => _played.contains(t.id);

  /// How far into an episode you are, 0 to 1; null when not started.
  double? progress(Track t) {
    final ms = _positions[t.id];
    final total = t.duration;
    if (ms == null || total == null || total.inMilliseconds <= 0) return null;
    return (ms / total.inMilliseconds).clamp(0.0, 1.0);
  }

  /// Time left, for "12 min left".
  Duration? remaining(Track t) {
    final ms = _positions[t.id];
    final total = t.duration;
    if (ms == null || total == null) return null;
    final left = total - Duration(milliseconds: ms);
    return left.isNegative ? Duration.zero : left;
  }

  /// Episodes you've started and not finished, the latest first.
  List<Track> get continueListening {
    final out = <Track>[];
    for (final id in _positions.keys.toList().reversed) {
      final json = _started[id];
      if (json == null) continue;
      try {
        final track = Track.fromJson(json);
        if (track.isPodcast && track.isPlayable) out.add(track);
      } on Object {
        // A damaged entry is skipped.
      }
      if (out.length >= 20) break;
    }
    return out;
  }

  void setPlayed(Track t, bool played) {
    final changed = played ? _played.add(t.id) : _played.remove(t.id);
    final cleared = _positions.remove(t.id) != null;
    _started.remove(t.id);
    _lastSaved.remove(t.id);
    if (changed || cleared) _changed();
  }

  /// The player calls this as an episode plays.
  void report(Track t, Duration position, Duration total) {
    if (!t.isPodcast) return;
    final length = total > Duration.zero ? total : (t.duration ?? Duration.zero);
    if (length > const Duration(minutes: 2) && length - position <= finishedWithin) {
      if (!_played.contains(t.id) || _positions.containsKey(t.id)) {
        _positions.remove(t.id);
        _started.remove(t.id);
        _lastSaved.remove(t.id);
        _played.add(t.id);
        _changed();
      }
      return;
    }
    if (position < _minimum) return;
    final last = _lastSaved[t.id];
    if (last != null && (position.inMilliseconds - last).abs() < _saveEvery.inMilliseconds) return;
    _lastSaved[t.id] = position.inMilliseconds;
    // Listening again to a finished episode makes it unplayed.
    _played.remove(t.id);
    _positions.remove(t.id);
    _positions[t.id] = position.inMilliseconds;
    _started.remove(t.id);
    _started[t.id] = t.toJson();
    while (_positions.length > maxPositions) {
      _started.remove(_positions.keys.first);
      _positions.remove(_positions.keys.first);
    }
    _changed();
  }

  void _changed() {
    while (_played.length > maxPlayed) {
      _played.remove(_played.first);
    }
    notifyListeners();
    _writer.saveLatestJson(_file, {
      'shows': [for (final s in _shows) s.toJson()],
      'positions': _positions,
      'started': {for (final id in _positions.keys) if (_started[id] != null) id: _started[id]},
      'played': _played.toList(),
      if (_auto.isNotEmpty) 'auto': _auto.toList(),
    });
  }

  /// Completes when everything has been written (before quitting).
  Future<void> flush() => _writer.idle;
}
