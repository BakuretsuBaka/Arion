import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/featured.dart';
import '../core/genres.dart';
import '../core/track.dart';
import '../sources/musify.dart';
import '../sources/source.dart';
import 'deezer_catalog.dart';
import 'snapshot_writer.dart';

/// The genre of songs whose source doesn't say: Deezer's for the album the song
/// is on, else Apple's for the song. Looked up in the background one song at a
/// time and kept on disk, so each is only ever asked once.
class GenreLookup extends ChangeNotifier {
  GenreLookup(
    this._file, {
    DeezerCatalog? deezer,
    Future<String> Function(Uri)? get,
    this.spacing = const Duration(milliseconds: 350),
    DateTime Function()? now,
  }) : _deezer = deezer ?? DeezerCatalog.shared,
       _get = get ?? getText,
       _injected = get != null,
       _now = now ?? DateTime.now;

  /// Set once the app has started; null in tests, which then ask nothing.
  static GenreLookup? shared;

  /// Moves on with every genre learnt.
  int revision = 0;

  final File _file;
  final DeezerCatalog _deezer;
  final Future<String> Function(Uri) _get;
  final bool _injected;
  final Duration spacing;
  final DateTime Function() _now;
  final _writer = SnapshotWriter();

  /// Song → what was found (nothing is a kept answer too) and when.
  final _answers = <String, ({List<String> genres, int at})>{};
  final _albums = <int, List<String>>{};
  final _queue = Queue<Track>();
  final _asked = <String>{};
  bool _running = false;
  Timer? _tell;
  bool _disposed = false;

  /// Whether songs are looked up at all (a setting).
  bool enabled = true;

  /// A song nobody knew a genre of is asked about again after this.
  static const retryAfter = Duration(days: 3);

  /// Songs not looked up yet.
  int get pending => _queue.length + (_running ? 1 : 0);

  /// Those of [pending] never asked about before. Asking again about one
  /// nobody knew a genre of is done without saying so.
  int get firstTime => _queue.where((t) => !_answers.containsKey(key(t))).length + (_runningNew ? 1 : 0);
  bool _runningNew = false;

  /// From this many new songs on, the lookup is worth a notice; a few added
  /// ones are done before anyone would read it.
  static const worthTelling = 20;

  /// Remembered for each song: lists ask it of every song they show.
  static String key(Track t) {
    final names = Track.namesKnown;
    if (_keys[t] case (final known, final key) when known == names) return key;
    final key = '${DeezerCatalog.artistOf(t.rawArtist)}|${DeezerCatalog.plain(t.rawTitle)}';
    _keys[t] = (names, key);
    return key;
  }

  static final _keys = Expando<(int, String)>();

  Future<void> load() async {
    try {
      for (final MapEntry(:key, :value) in (await readJsonMap(_file)).entries) {
        if (value is! Map) continue;
        final genres = value['g'], at = value['at'];
        if (genres is List && at is int) {
          _answers[key] = (genres: cleanGenres(genres.whereType<String>()), at: at);
        }
      }
      revision++;
      notifyListeners();
    } catch (_) {
      // Asked again when needed.
    }
  }

  /// The most genres shown for a song (a setting): its first few.
  static int limit = defaultLimit;
  static const defaultLimit = 3;

  /// [of] for whoever is asking without holding a lookup.
  static List<String> genresOf(Track t) => shared?.of(t) ?? t.genres.take(limit).toList();

  /// The genres of [t], at most [limit]: its own, else what was found for it.
  /// Empty when none is known (yet).
  List<String> of(Track t) =>
      (t.genres.isNotEmpty ? t.genres : _answers[key(t)]?.genres ?? const <String>[]).take(limit).toList();

  bool _fresh(Track t) {
    final answer = _answers[key(t)];
    if (answer == null) return false;
    return answer.genres.isNotEmpty || _now().millisecondsSinceEpoch - answer.at < retryAfter.inMilliseconds;
  }

  /// Looks up the songs that have no genre yet, at most [limit] of them, in
  /// order. Songs already asked about are skipped.
  void want(Iterable<Track> tracks, {int limit = 400}) {
    if (!enabled) return;
    var added = 0;
    for (final t in tracks) {
      if (added >= limit) break;
      if (t.isRadio || t.isPodcast || t.artist == 'Unknown artist' || t.title.trim().isEmpty) continue;
      if (t.genres.isNotEmpty || _fresh(t) || !_asked.add(key(t))) continue;
      _queue.add(t);
      added++;
    }
    if (added > 0) {
      _tellSoon();
      unawaited(_run());
    }
  }

  Future<void> _run() async {
    if (_running || _disposed) return;
    _running = true;
    try {
      while (_queue.isNotEmpty && !_disposed) {
        if (!_injected && httpClient.offline) {
          // Asked again when the song is wanted next.
          for (final t in _queue) {
            _asked.remove(key(t));
          }
          _queue.clear();
          break;
        }
        final t = _queue.removeFirst();
        _runningNew = !_answers.containsKey(key(t));
        final List<String>? found;
        try {
          found = await _find(t);
        } catch (_) {
          // Offline or refused: not remembered, so it is asked again later.
          _asked.remove(key(t));
          continue;
        }
        _remember(t, found);
        final wasNew = _runningNew;
        _runningNew = false;
        if (found != null && found.isNotEmpty || wasNew && firstTime == worthTelling - 1) _tellSoon();
        await Future<void>.delayed(spacing);
      }
    } finally {
      _running = false;
      _runningNew = false;
      _save();
      _tellSoon();
    }
  }

  void _remember(Track t, List<String>? found) {
    _answers[key(t)] = (genres: found ?? const [], at: _now().millisecondsSinceEpoch);
    _unsaved = true;
    // The file holds every answer: with many songs to ask about, it is
    // written now and then, and once they are done.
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
      for (final e in _answers.entries) e.key: {'g': e.value.genres, 'at': e.value.at},
    }, background: _answers.length > 500));
  }

  /// Saves what was found since the last time, before quitting.
  Future<void> flush() {
    _save();
    return _writer.idle;
  }

  /// The genres of [t] now: its own, else the answer kept for it, else the
  /// song is looked up right away (and the answer kept). Empty when none is
  /// known, lookups are off, or the services can't be reached.
  Future<List<String>> ensure(Track t) async {
    if (t.genres.isNotEmpty || !enabled) return of(t);
    if (t.isRadio || t.isPodcast || t.artist == 'Unknown artist' || t.title.trim().isEmpty) return const [];
    if (!_fresh(t)) {
      if (!_injected && httpClient.offline) return const [];
      try {
        _remember(t, await _find(t).timeout(const Duration(seconds: 20)));
      } catch (_) {
        return const [];
      }
    }
    return of(t);
  }

  /// Not too often: the lists made from this are made again each time.
  void _tellSoon() {
    if (_disposed) return;
    _tell ??= Timer(const Duration(seconds: 1), () {
      _tell = null;
      revision++;
      if (!_disposed) notifyListeners();
    });
  }

  Future<List<String>?> _find(Track t) async {
    // Musify's own page says it, and no other service knows its songs as well.
    final page = t.origin == TrackOrigin.musify ? t.pageUrl : null;
    if (page != null && page.startsWith('${MusifySource.base}/')) {
      final genres = cleanGenres(await MusifySource.genresIn(await _get(Uri.parse(page))));
      if (genres.isNotEmpty) return genres;
    }
    final album = await _deezer.albumOf(t);
    if (album != null) {
      final known = _albums[album.id];
      if (known != null) return known;
      final body = jsonDecode(await _get(Uri.https('api.deezer.com', '/album/${album.id}')));
      final genres = cleanGenres([
        for (final g in ((body as Map)['genres'] as Map?)?['data'] as List? ?? const [])
          if (g is Map) '${g['name']}',
      ]);
      if (genres.isNotEmpty) return _albums[album.id] = genres;
    }
    final body = jsonDecode(
      await _get(Uri.https('itunes.apple.com', '/search', {
        'term': '${Track.primaryArtist(t.rawArtist)} ${bareTitle(t.rawTitle)}',
        'entity': 'song',
        'limit': '5',
      })),
    );
    for (final r in ((body as Map)['results'] as List? ?? const []).whereType<Map>()) {
      if (DeezerCatalog.plain('${r['trackName']}') == DeezerCatalog.plain(t.rawTitle) &&
          DeezerCatalog.artistOf('${r['artistName']}') == DeezerCatalog.artistOf(t.rawArtist)) {
        final genres = cleanGenres(['${r['primaryGenreName']}']);
        if (genres.isNotEmpty) return genres;
      }
    }
    return null;
  }

  /// Done asking and saving.
  Future<void> get idle async {
    while (_running || _queue.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await _writer.idle;
  }

  @override
  void dispose() {
    _disposed = true;
    _tell?.cancel();
    super.dispose();
  }
}
