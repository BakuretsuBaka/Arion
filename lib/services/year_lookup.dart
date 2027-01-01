import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/track.dart';
import '../sources/source.dart';
import 'deezer_catalog.dart';
import 'snapshot_writer.dart';

/// The release year of songs whose file or source doesn't say, for year:
/// searches: the one album pages show (Deezer's, for a release named like the
/// album). Asked once per album and kept on disk.
class YearLookup extends ChangeNotifier {
  YearLookup(this._file, {DeezerCatalog? deezer, this.spacing = const Duration(milliseconds: 350), DateTime Function()? now})
      : _deezer = deezer ?? DeezerCatalog.shared,
        _now = now ?? DateTime.now;

  /// Set once the app has started; null in tests, which then ask nothing.
  static YearLookup? shared;

  final File _file;
  final DeezerCatalog _deezer;
  final DateTime Function() _now;
  final Duration spacing;
  final _writer = SnapshotWriter();

  /// Album → its year (0 when none was found) and when it was asked.
  final _answers = <String, (int, int)>{};
  final _queue = Queue<Track>();
  final _asked = <String>{};
  bool _running = false;
  Timer? _tell;
  bool _disposed = false;

  /// Counts what has arrived, so lists filtered by year are made again.
  int revision = 0;

  /// An album nobody knew the year of is asked about again after this.
  static const retryAfter = Duration(days: 3);

  /// Remembered for each song, as in [GenreLookup.key].
  static String key(Track t) {
    final names = Track.namesKnown;
    if (_keys[t] case (final known, final key) when known == names) return key;
    final key = '${DeezerCatalog.artistOf(t.rawArtist)}|${DeezerCatalog.plain(t.album)}';
    _keys[t] = (names, key);
    return key;
  }

  static final _keys = Expando<(int, String)>();

  Future<void> load() async {
    try {
      for (final MapEntry(:key, :value) in (await readJsonMap(_file)).entries) {
        if (value case [final int year, final int at]) _answers[key] = (year, at);
      }
    } catch (_) {
      // Asked again when needed.
    }
  }

  /// [t]'s own year, else the one found for its album, else null.
  int? of(Track t) {
    if (t.year case final year? when year > 1000) return year;
    final found = _answers[key(t)]?.$1 ?? 0;
    return found > 0 ? found : null;
  }

  static int? yearFor(Track t) => shared?.of(t) ?? ((t.year ?? 0) > 1000 ? t.year : null);

  bool _needed(Track t) {
    if (t.isRadio || t.isPodcast || (t.year ?? 0) > 1000 || t.album == 'Unknown album' || t.artist == 'Unknown artist') return false;
    final answer = _answers[key(t)];
    return answer == null || (answer.$1 == 0 && _now().millisecondsSinceEpoch - answer.$2 >= retryAfter.inMilliseconds);
  }

  /// Looks up, in the background, the years [tracks] are missing.
  void want(Iterable<Track> tracks, {int limit = 400}) {
    var added = 0;
    for (final t in tracks) {
      if (added >= limit) break;
      if (!_needed(t) || !_asked.add(key(t))) continue;
      _queue.add(t);
      added++;
    }
    if (added > 0) unawaited(_run());
  }

  /// Looks [t]'s year up right away if it has none yet.
  Future<void> ensure(Track t) async {
    if (!_needed(t) || httpClient.offline) return;
    try {
      _remember(t, await _deezer.yearOf(t, strict: true));
      _tellSoon();
    } catch (_) {
      // Asked again next time.
    }
  }

  Future<void> _run() async {
    if (_running || _disposed) return;
    _running = true;
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final t = _queue.removeFirst();
        if (httpClient.offline) {
          _asked.remove(key(t));
          continue;
        }
        try {
          _remember(t, await _deezer.yearOf(t, strict: true));
          _tellSoon();
        } catch (_) {
          _asked.remove(key(t));
        }
        await Future<void>.delayed(spacing);
      }
    } finally {
      _running = false;
      _save();
    }
  }

  void _remember(Track t, int? year) {
    _asked.remove(key(t));
    _answers[key(t)] = (year ?? 0, _now().millisecondsSinceEpoch);
    _unsaved = true;
    // As in [GenreLookup]: now and then, and once all are done.
    if (!_running || _sinceSave.elapsed >= _saveEvery) _save();
  }

  bool _unsaved = false;
  final _sinceSave = Stopwatch()..start();
  static const _saveEvery = Duration(seconds: 10);

  void _save() {
    if (!_unsaved) return;
    _unsaved = false;
    _sinceSave.reset();
    unawaited(_writer.saveLatestJson(_file, {
      for (final e in _answers.entries) e.key: [e.value.$1, e.value.$2],
    }, background: _answers.length > 500));
  }

  /// Saves what was found since the last time, before quitting.
  Future<void> flush() {
    _save();
    return _writer.idle;
  }

  /// Not too often: the lists made from this are made again each time.
  void _tellSoon() {
    if (_disposed) return;
    _tell ??= Timer(const Duration(seconds: 1), () {
      _tell = null;
      if (_disposed) return;
      revision++;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _tell?.cancel();
    super.dispose();
  }
}
