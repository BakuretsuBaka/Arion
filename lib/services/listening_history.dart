import 'listenbrainz.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';

import '../core/featured.dart';
import '../core/external_track.dart';
import '../core/names.dart';
import '../core/song_identity.dart';
import '../core/track.dart';
import 'genre_lookup.dart';
import 'year_lookup.dart';
import 'player.dart';
import 'settings.dart';
import 'snapshot_writer.dart';
import 'recap_playlist.dart';
import 'year_recap.dart';

/// What you played and when, kept only while you have it switched on. It
/// leaves this device only in your backups and to the devices you sync with
/// (encrypted, if they do so through a server).
/// Smart playlists are made from it.
class ListeningHistory extends ChangeNotifier {
  ListeningHistory._(this._file);

  /// Plays are kept from the start of last year, and while January still
  /// shows the recap of that year, from the year before, which it is compared
  /// with.
  static const _maxPlays = 60000;
  static const smartSize = 30;

  /// A smart list appears once it has this many songs…
  static const smartMin = 10;

  /// …and then stays as it is this long, like Spotify's.
  static const _smartFor = Duration(days: 5);

  final File _file;
  final _writer = SnapshotWriter();
  final _tracks = <String, Track>{};

  /// Oldest first.
  final _plays = <(String, int)>[];

  /// How long each play was really listened to, in ms, where it was
  /// measured (older plays were not).
  final _heardMs = <(String, int), int>{};

  /// The smart lists as last made: name → (when, song ids).
  final _smart = <String, (int, List<String>)>{};

  /// Copies of one song from different sources count as one: id → the id it
  /// is counted as (see [SongIdentity]). Made when first needed, and again
  /// after the history changes.
  Map<String, String>? _same;

  String _counted(String id) {
    var same = _same;
    if (same == null) {
      final plays = <String, int>{};
      for (final (id, _) in _plays) {
        plays[id] = (plays[id] ?? 0) + 1;
      }
      same = _same = SongIdentity.merge(_tracks.values, plays);
    }
    return same[id] ?? id;
  }

  /// When the history was last cleared here: syncing brings nothing back
  /// from before that.
  int _clearedAt = 0;
  int get clearedAt => _clearedAt;

  /// Changes when what is saved does, a play's listening time included, for
  /// sync to notice.
  String get syncMark => '${_plays.length}:${_plays.lastOrNull?.$2}:$_revision';
  int _revision = 0;

  /// Like [syncMark], but only for what was done here, not what sync brought.
  int get localChanges => _localChanges;
  int _localChanges = 0;

  bool get isEmpty => _plays.isEmpty;
  int get length => _plays.length;

  static Future<ListeningHistory> load(File file) async {
    final history = ListeningHistory._(file);
    try {
      if (await file.exists()) history._add(await readJsonMap(file));
    } catch (e) {
      debugPrint('Could not read the listening history: ${e.runtimeType}');
      await setAsideDamaged(file);
    }
    return history;
  }

  /// Returns when the play is stamped, to add its listening time later.
  int record(Track song, [DateTime? at]) {
    _tracks[song.id] = song;
    final stamp = (at ?? DateTime.now()).millisecondsSinceEpoch;
    _plays.add((song.id, stamp));
    _trim(at ?? DateTime.now());
    _localChanges++;
    _save();
    return stamp;
  }

  /// How long the play of [id] at [at] has been listened to so far. Saved
  /// with the next [saveHeard] or change.
  void heard(String id, int at, Duration time) {
    _heardMs[(_moved[id] ?? id, at)] = time.inMilliseconds;
    _unsaved = true;
  }

  /// Time was heard that no write has in it yet.
  bool _unsaved = false;

  /// Songs that changed id since Arion started: one may still be playing.
  final _moved = <String, String>{};

  /// Whether the song [id] is now [next].
  bool movedTo(String id, String next) => _moved[id] == next;

  /// The song [id] is now [next] (a file that moved): its plays follow.
  void replaceTrack(String id, Track next) {
    _moved[id] = next.id;
    if (_tracks.remove(id) == null) return;
    _tracks[next.id] = next;
    for (var i = 0; i < _plays.length; i++) {
      final (song, at) = _plays[i];
      if (song != id) continue;
      _plays[i] = (next.id, at);
      if (_heardMs.remove((id, at)) case final ms?) _heardMs[(next.id, at)] = ms;
    }
    for (final (_, ids) in _smart.values) {
      for (var i = 0; i < ids.length; i++) {
        if (ids[i] == id) ids[i] = next.id;
      }
    }
    _localChanges++;
    _save();
  }

  void saveHeard() {
    _revision++;
    _localChanges++;
    _write();
  }

  void clear() {
    _tracks.clear();
    _plays.clear();
    _heardMs.clear();
    _smart.clear();
    _clearedAt = DateTime.now().millisecondsSinceEpoch;
    _localChanges++;
    _save();
  }

  /// For a paired device. A file of yours goes by the name both devices know
  /// it by ([out]), and is left out when it has none.
  Map<String, dynamic> toSync(String? Function(String id) out) {
    final tracks = <String, Object>{};
    final plays = <List<Object>>[];
    for (final (id, at) in _plays) {
      final track = _tracks[id];
      if (track == null) continue;
      // An online song can stand in for a file of another device.
      final file = track.isLocal || (out(id)?.startsWith('file:') ?? false);
      final sent = file ? out(id) : id;
      if (sent == null) continue;
      if (!file) tracks[sent] ??= track.toPortableJson();
      plays.add([sent, at, ?_heardMs[(id, at)]]);
    }
    return {'tracks': tracks, 'plays': plays};
  }

  /// Adds a paired device's plays. [local] finds this device's file for one
  /// of its files; plays of a song that isn't here are left for later.
  void mergeSynced(Map<String, dynamic> j, {required Track? Function(String sent) local}) {
    final plays = j['plays'];
    final tracks = j['tracks'];
    if (plays is! List || tracks is! Map) return;
    // By time alone: the same play can name another copy of the song on
    // each device, and two plays never start in the same millisecond.
    final mine = <int, List<String>>{};
    for (final (id, at) in _plays) {
      (mine[at] ??= []).add(id);
    }
    var changed = false;
    for (final play in plays) {
      if (play case [final String sent, final int at, ...final rest] when at > _clearedAt) {
        // Two devices can have started different songs in one millisecond.
        final there = mine[at];
        var id = there == null ? null : _sameSong(there, sent, sent.startsWith('file:') ? local(sent) : null, tracks[sent]);
        if (id == null) {
          Track? track;
          try {
            track = sent.startsWith('file:') ? local(sent) : _tracks[sent] ?? trackFromExternalJson(tracks[sent]);
          } catch (_) {
            continue; // One damaged entry doesn't cost the rest.
          }
          if (track == null || (!sent.startsWith('file:') && (track.id != sent || track.isLocal))) continue;
          _tracks.putIfAbsent(track.id, () => track!);
          id = track.id;
          (mine[at] ??= []).add(id);
          _plays.add((id, at));
          changed = true;
        }
        if (rest.firstOrNull case final int ms when ms > (_heardMs[(id, at)] ?? 0)) {
          _heardMs[(id, at)] = ms;
          changed = true;
        }
      }
    }
    if (!changed) return;
    _plays.sort((a, b) => a.$2.compareTo(b.$2));
    _trim(DateTime.now());
    // The smart lists stay as made: they change every few days, not per sync.
    _save();
  }

  /// The one of [ids] that is the song a paired device calls [sent]: by its
  /// id, else as another copy of it, with the same artist and title.
  String? _sameSong(List<String> ids, String sent, Track? file, Object? json) {
    for (final id in ids) {
      if (id == sent || id == file?.id) return id;
    }
    final title = file?.rawTitle ?? (json is Map ? json['title'] : _tracks[sent]?.rawTitle);
    final artist = file?.rawArtist ?? (json is Map ? json['artist'] : _tracks[sent]?.rawArtist);
    if (title is! String || artist is! String) return null;
    // The whole title: "One" is not "Someone". One that is all in brackets
    // is compared as written.
    String plain(String s) => switch (normalizeName(bareTitle(s))) { '' => s.trim().toLowerCase(), final name => name };
    return ids.where((id) {
      final track = _tracks[id];
      return track != null && sameArtist(track.rawArtist, artist) && plain(track.rawTitle) == plain(title);
    }).firstOrNull;
  }

  /// For a backup. Local files are left out: they only exist here.
  Map<String, dynamic> toBackup() => {
    'tracks': {
      for (final t in _tracks.values)
        if (!t.isLocal) t.id: t.toPortableJson(),
    },
    'plays': [
      for (final (id, at) in _plays)
        if (_tracks[id]?.isLocal == false) [id, at, ?_heardMs[(id, at)]],
    ],
  };

  /// Adds a backup's plays to what is here. A backup can come from anywhere,
  /// so its songs are checked like any other imported song.
  void merge(Map<String, dynamic> j) {
    _add(j, external: true);
    _trim(DateTime.now());
    _smart.clear(); // make the lists again from what is here now
    _save();
  }

  void _add(Map<String, dynamic> j, {bool external = false}) {
    // Only from this device's own file; a backup's lists aren't taken over.
    if (!external && j['clearedAt'] is int) _clearedAt = j['clearedAt'] as int;
    if (!external && j['smart'] is Map) {
      for (final MapEntry(:key, :value) in (j['smart'] as Map).entries) {
        if (key is String && value is List && value.length == 2) {
          if ((value[0], value[1]) case (final int at, final List<dynamic> ids)) {
            _smart[key] = (at, ids.whereType<String>().toList());
          }
        }
      }
    }
    if (!external && j['recapPlaylists'] is Map) {
      for (final MapEntry(:key, :value) in (j['recapPlaylists'] as Map).entries) {
        if (int.tryParse('$key') case final year? when value is String) _recapPlaylists[year] = value;
      }
    }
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
        if (play case [final String id, final int at, ...final rest] when _tracks.containsKey(id)) {
          // A play seen twice (twice in one file, or already here) counts once.
          final isNew = known.add((id, at));
          if (isNew) _plays.add((id, at));
          if (rest.firstOrNull case final int ms when ms > (_heardMs[(id, at)] ?? 0)) _heardMs[(id, at)] = ms;
        }
      }
      _plays.sort((a, b) => a.$2.compareTo(b.$2));
    }
  }

  void _trim(DateTime now) {
    final recapped = RecapPlaylist.seasonYear(now) ?? now.year;
    final oldest = DateTime(min(recapped, now.year) - 1).millisecondsSinceEpoch;
    var drop = _plays.indexWhere((p) => p.$2 >= oldest);
    if (drop < 0) drop = _plays.length;
    if (_plays.length - drop > _maxPlays) drop = _plays.length - _maxPlays;
    if (drop == 0) return;
    _plays.removeRange(0, drop);
    final kept = {..._plays};
    _heardMs.removeWhere((key, _) => !kept.contains(key));
    final used = {for (final p in _plays) p.$1};
    _tracks.removeWhere((id, _) => !used.contains(id));
  }

  void _save() {
    _revision++;
    _same = null;
    notifyListeners();
    _write();
  }

  /// Saves without telling listeners: a list can be remade while the
  /// screen is being built.
  void _write() {
    _unsaved = false;
    _writer.saveLatestJson(_file, {
      'tracks': {for (final t in _tracks.values) t.id: t.toJson()},
      'plays': [for (final (id, at) in _plays) [id, at, ?_heardMs[(id, at)]]],
      'smart': {for (final MapEntry(:key, :value) in _smart.entries) key: [value.$1, value.$2]},
      'recapPlaylists': {for (final e in _recapPlaylists.entries) '${e.key}': e.value},
      if (_clearedAt > 0) 'clearedAt': _clearedAt,
    }, background: _plays.length > 500);
  }

  /// Saves what is only in memory, then waits for it: quitting while a song
  /// plays keeps the time heard of it.
  Future<void> flush() {
    if (_unsaved) saveHeard();
    return _writer.idle;
  }

  // ---- yearly recap ----
  /// The years something was played in, newest first.
  List<int> get years => YearRecap.yearsOf([for (final p in _plays) p.$2]);

  YearRecap? recap(int year) => YearRecap.of(
    year,
    [for (final (id, at) in _plays) (_counted(id), at)],
    _tracks,
    heard: {for (final MapEntry(key: (id, at), :value) in _heardMs.entries) (_counted(id), at): value},
    genreOf: (t) => GenreLookup.shared?.of(t) ?? t.genres,
    yearOf: YearLookup.yearFor,
    asPlayed: _plays,
  );

  /// The "Your Top Songs" playlist made for each year, so deleting it
  /// doesn't bring it back.
  final _recapPlaylists = <int, String>{};
  String? recapPlaylistId(int year) => _recapPlaylists[year];

  void markRecapPlaylistMade(int year, String playlistId) {
    _recapPlaylists[year] = playlistId;
    _write();
  }

  /// Played most in the last 30 days.
  List<Track> onRepeat([DateTime? now]) {
    final time = now ?? DateTime.now();
    final from = time.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    return _kept('onRepeat', time, () => _top(_count((at) => at >= from), atLeast: 2));
  }

  /// Played a lot before, not at all in the last 30 days.
  List<Track> repeatRewind([DateTime? now]) {
    final time = now ?? DateTime.now();
    final from = time.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    final list = _kept('repeatRewind', time, () {
      final recent = {for (final (id, at) in _plays) if (at >= from) _counted(id)};
      // Only the last year: the older plays are kept for the yearly recap.
      final since = time.subtract(const Duration(days: 365)).millisecondsSinceEpoch;
      return _top(_count((at) => at < from && at >= since)..removeWhere((id, _) => recent.contains(id)), atLeast: 3);
    });
    // The two were maybe made on different days; no song is in both.
    final current = {for (final t in onRepeat(time)) t.id};
    return [for (final t in list) if (!current.contains(t.id)) t];
  }

  /// The list made in the last five days, or a new one from [make] if that
  /// has enough songs. Until it does, an older list stays.
  List<Track> _kept(String name, DateTime now, List<Track> Function() make) {
    final last = _smart[name];
    final age = last == null ? null : now.millisecondsSinceEpoch - last.$1;
    if (age == null || age < 0 || age >= _smartFor.inMilliseconds) {
      final fresh = make();
      if (fresh.length >= smartMin) {
        _smart[name] = (now.millisecondsSinceEpoch, [for (final t in fresh) t.id]);
        _write();
        return fresh;
      }
    }
    return [for (final id in last?.$2 ?? const <String>[]) ?_tracks[id]];
  }

  /// id → (plays, latest).
  Map<String, (int, int)> _count(bool Function(int at) counts) {
    final out = <String, (int, int)>{};
    for (final (played, at) in _plays) {
      final id = _counted(played);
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
  PlayCounter(this.player, this.settings, this.history, [this.scrobbler]) {
    player.positionListenable.addListener(_tick);
    player.addListener(_onPlayer);
  }

  bool _wasPlaying = false;

  /// Paused: what was heard is saved now, not only with the next song, which
  /// may never come.
  void _onPlayer() {
    final playing = player.playing;
    if (_wasPlaying && !playing && _counted && _playedAt != null) history.saveHeard();
    _wasPlaying = playing;
  }

  final PlayerService player;
  final SettingsService settings;
  final ListeningHistory history;
  final ListenBrainz? scrobbler;
  bool _announced = false, _scrobbled = false;
  DateTime _startedAt = DateTime.now();

  String? _id;
  Duration _last = Duration.zero, _heard = Duration.zero;

  /// The time that took: at double speed, half as long as what was heard.
  Duration _listened = Duration.zero;
  bool _counted = false;
  int? _playedAt;

  /// What was heard with history on, which is what makes a play one to note.
  Duration _noted = Duration.zero;

  void _tick() {
    final song = player.current, at = player.position;
    // Keep the interrupted ordinary play's accounting, but never add time
    // from a recap or Audio Lab preview (even one with the same track id).
    // Rebaseline throughout restoration, which can move the playhead again.
    if (player.previewAudio) {
      _last = at;
      return;
    }
    if (song == null || player.isPrank(song)) return;
    // The same playback, of a file that moved (a liked song's copy).
    if (_id case final id? when id != song.id && history.movedTo(id, song.id)) _id = song.id;
    // Another song, or the same one from the start again (repeat one).
    if (song.id != _id || (_counted && at < const Duration(seconds: 2) && at < _last)) {
      if (_counted) history.saveHeard();
      _playedAt = null;
      _id = song.id;
      _heard = Duration.zero;
      _listened = Duration.zero;
      _noted = Duration.zero;
      _counted = false;
      _announced = false;
      _scrobbled = false;
      _last = at;
      return;
    }
    final step = at - _last;
    _last = at;
    if (!player.playing || step <= Duration.zero || step > const Duration(seconds: 2)) return;
    _heard += step;
    // Switched off, a play already noted stops gaining time.
    // A remix's own time passes a second a second, whatever its speed.
    if (settings.recordHistory) {
      _listened += step * (1 / player.clockRate);
      _noted += step;
    }
    _scrobble(song);
    // Past the point where it counted, the rest of the song adds to its time.
    if (_counted && _playedAt != null && settings.recordHistory) history.heard(song.id, _playedAt!, _listened);
    var needed = const Duration(seconds: 30);
    if (player.duration > Duration.zero && player.duration ~/ 2 < needed) needed = player.duration ~/ 2;
    if (_heard >= needed) _counted = true;
    if (_playedAt != null || _noted < needed) return;
    if (settings.recordHistory && !song.isRadio && !song.isPodcast && !player.previewing && !song.fromJamHost) {
      _playedAt = history.record(song);
      history.heard(song.id, _playedAt!, _listened);
    }
  }

  /// ListenBrainz's own rule: half the song or four minutes, whichever first.
  void _scrobble(Track song) {
    final to = scrobbler;
    if (to == null || song.isRadio || song.isPodcast || player.previewing || song.fromJamHost) return;
    if (!_announced) {
      _announced = true;
      _startedAt = DateTime.now().subtract(_heard);
      to.playingNow(song).ignore();
    }
    var needed = const Duration(minutes: 4);
    if (player.duration > Duration.zero && player.duration ~/ 2 < needed) needed = player.duration ~/ 2;
    if (_scrobbled || _heard < needed) return;
    _scrobbled = true;
    to.listened(song, _startedAt).ignore();
  }

  void dispose() {
    player.positionListenable.removeListener(_tick);
    player.removeListener(_onPlayer);
    if (_counted) history.saveHeard();
  }
}
