import 'dart:math';

import 'featured.dart';
import 'track.dart';

typedef QueueContent = ({List<Track> order, List<bool> queued, List<Track> original});

/// Songs taken out, with the id of the one each came after.
typedef QueueCleared = ({List<(Track, bool, String?)> order, List<(Track, String?)> original});

/// The play queue as plain data: which songs, in what order, which one is
/// current, and which were added with "Add to queue". No audio, no files:
/// [PlayerService] plays what this says, so the order rules can be tested
/// on their own.
///
/// Like Spotify, songs added with "Add to queue" play right after the
/// current song, in the order they were added, before the rest of the album
/// or playlist.
class PlayQueue {
  /// What the queue was started from (album, playlist, …) in its own order.
  /// Songs added with "Add to queue" aren't part of it.
  List<Track> _original = [];
  List<Track> _order = [];

  /// For each entry of [order]: true if the user added it to the queue.
  List<bool> _queued = [];

  /// The current song's position in [order]; -1 when nothing is loaded.
  int index = -1;

  /// Goes up each time the queue becomes another one, so that songs still
  /// being looked up for it can tell.
  int serial = 0;

  /// What started it, where more of its songs can be asked for.
  Object? owner;

  /// Songs smart shuffle put in: not part of the album or playlist, so
  /// leaving shuffle takes them out again.
  final Set<String> _suggested = {};

  bool isSuggested(int i) => i >= 0 && i < _order.length && !_queued[i] && _suggested.contains(_order[i].id);

  /// Suggestions you added to the list while it plays: its songs, but they can
  /// still be told from those it had.
  final Set<String> _kept = {};

  bool isKept(int i) => i >= 0 && i < _order.length && !_queued[i] && _kept.contains(_order[i].id);

  int get suggestionsAhead => [for (var i = index + 1; i < _order.length; i++) if (isSuggested(i)) i].length;

  static String nameKey(Track t) => '${bareTitle(t.rawTitle).trim().toLowerCase()}|${Track.primaryArtist(t.rawArtist).trim().toLowerCase()}';

  /// Puts songs of [found] that aren't there yet one after every [every] songs
  /// still to come. False when none found a place.
  bool suggest(List<Track> found, {int every = 3}) {
    if (current == null) return false;
    _retiring = false;
    final ids = {for (final t in _order) t.id, for (final t in _original) t.id};
    final names = {for (final t in _order) nameKey(t), for (final t in _original) nameKey(t)};
    final add = [
      for (final t in found)
        if (ids.add(t.id) && names.add(nameKey(t))) t,
    ];
    var placed = 0, songs = 0;
    var i = index + 1 + queuedCount;
    while (i < _order.length && placed < add.length) {
      if (isSuggested(i)) {
        songs = 0;
      } else if (!_queued[i] && ++songs == every && !isSuggested(i + 1)) {
        _insertSuggestion(++i, add[placed++]);
        songs = 0;
      }
      i++;
    }
    // A short list still gets one, at its end.
    if (placed < add.length && suggestionsAhead == 0 && upNextCount > queuedCount) {
      _insertSuggestion(_order.length, add[placed++]);
    }
    return placed > 0;
  }

  void _insertSuggestion(int at, Track t) {
    _suggested.add(t.id);
    _order.insert(at, t);
    _queued.insert(at, false);
  }

  /// The suggestions still to come, placed again every [every] songs. Those
  /// with no place left are dropped.
  void respaceSuggestions(int every) {
    final ahead = [for (var i = index + 1; i < _order.length; i++) if (isSuggested(i)) _order[i]];
    for (var i = _order.length - 1; i > index; i--) {
      if (!isSuggested(i)) continue;
      _order.removeAt(i);
      _queued.removeAt(i);
    }
    _suggested.removeAll([for (final t in ahead) t.id]);
    suggest(ahead, every: every);
  }

  /// Suggestions are no longer wanted: the one still playing goes when left.
  bool _retiring = false;
  void keepSuggestions() => _retiring = false;

  /// Takes out the suggestions, but not the one playing.
  void removeSuggestions() {
    _retiring = true;
    for (var i = _order.length - 1; i >= 0; i--) {
      if (i == index || !isSuggested(i)) continue;
      _order.removeAt(i);
      _queued.removeAt(i);
      if (i < index) index--;
    }
  }

  /// A suggestion you added to the list is one of its songs from here on.
  void keepSuggestion(Track t) {
    if (!_suggested.remove(t.id)) return;
    _kept.add(t.id);
    _original = [..._original, t];
  }

  /// Taken out of the list again: a suggestion as before.
  void unkeepSuggestion(Track t) {
    if (!_kept.remove(t.id)) return;
    _suggested.add(t.id);
    _original = [for (final o in _original) if (o.id != t.id) o];
    // Without smart shuffle none is left ahead.
    if (_retiring) removeSuggestions();
  }

  void _another() {
    serial++;
    owner = null;
  }

  List<Track> get order => _order;
  List<Track> get original => _original;
  List<bool> get queued => _queued;
  int get length => _order.length;
  bool get isEmpty => _order.isEmpty;

  Track? get current => index >= 0 && index < _order.length ? _order[index] : null;

  Track trackAt(int i) => _order[i];

  bool isQueued(int i) => i >= 0 && i < _queued.length && _queued[i];

  int get upNextCount => index < 0 ? 0 : max(0, _order.length - index - 1);

  Track? get firstUpNext => upNextCount == 0 ? null : _order[index + 1];

  List<Track> get upNext => index < 0 ? const [] : _order.sublist(min(index + 1, _order.length));

  /// How many of [upNext] (from the start) were added with "Add to queue".
  int get queuedCount {
    var n = 0;
    for (var k = index + 1; k < _order.length && _queued[k]; k++) {
      n++;
    }
    return n;
  }

  /// The next song [canPlay] accepts after the current one; with [wrap] it
  /// continues from the top (repeat all).
  int? nextPlayable(bool Function(Track) canPlay, {required bool wrap}) {
    if (index < 0) return null;
    final limit = wrap ? _order.length : _order.length - index - 1;
    for (var step = 1; step <= limit; step++) {
      final i = (index + step) % _order.length;
      if (canPlay(_order[i])) return i;
    }
    return null;
  }

  /// Moves on to the song at [to] and returns where it is now. The song left
  /// behind, if it was added with "Add to queue", has had its turn and is taken
  /// out, like Spotify: repeating doesn't bring it back. [keep] leaves it, for
  /// one that never played.
  int goTo(int to, {bool keep = false}) {
    if (!keep && to != index && (isQueued(index) || _retiring && isSuggested(index))) {
      _order.removeAt(index);
      _queued.removeAt(index);
      if (to > index) to--;
    }
    return index = to;
  }

  /// Songs added with "Add to queue" that haven't been played yet.
  List<Track> get waiting => index < 0 ? const [] : [for (var k = index + 1; k < _order.length; k++) if (_queued[k]) _order[k]];

  /// A new queue: [order] as it will play, [original] as the album or
  /// playlist lists it. [waiting] songs stay in it, to play right after the
  /// song at [after]. [index] is -1 until the caller sets it, when the song
  /// actually starts.
  void replace(List<Track> order, List<Track> original, {List<Track> waiting = const [], int after = 0}) {
    _another();
    _original = original;
    _order = order;
    _suggested.clear();
    _kept.clear();
    _retiring = false;
    _queued = List.filled(order.length, false, growable: true);
    // The old place means nothing in the new queue.
    index = -1;
    if (waiting.isEmpty) return;
    final at = min(after + 1, order.length);
    _order.insertAll(at, waiting);
    _queued.insertAll(at, List.filled(waiting.length, true));
  }

  /// Before jumping ahead to [to]. Past songs added to the queue, wherever
  /// they are on the way, they are moved along, to stay next; to one of them,
  /// those before it are skipped for good, like Spotify. Returns where the
  /// song at [to] ends up.
  int keepQueuedAfter(int to) {
    if (index < 0 || to <= index || to >= _order.length) return to;
    final passed = <Track>[];
    final skipping = _queued[to];
    var target = to;
    for (var k = to - 1; k > index; k--) {
      if (!_queued[k]) continue;
      passed.insert(0, _order.removeAt(k));
      _queued.removeAt(k);
      target--;
    }
    if (skipping) return target;
    _order.insertAll(target + 1, passed);
    _queued.insertAll(target + 1, List.filled(passed.length, true));
    return target;
  }

  /// Puts [add] after the current song: after earlier "Add to queue" songs,
  /// or straight after the current one when [next] ("Play next").
  /// Returns where they went.
  int addToQueue(List<Track> add, {bool next = false}) {
    final at = index + 1 + (next ? 0 : queuedCount);
    _order.insertAll(at, add);
    _queued.insertAll(at, List.filled(add.length, true));
    return at;
  }

  /// Puts [t] at [at] to play once: like a song added to the queue, it is
  /// gone once left.
  void insertOnce(int at, Track t) {
    _order.insert(at, t);
    _queued.insert(at, true);
    if (at <= index) index++;
  }

  /// Removes the song at [i]; the current song can't be removed.
  bool removeAt(int i) {
    if (i == index || i < 0 || i >= _order.length) return false;
    final t = _order.removeAt(i);
    if (!_queued.removeAt(i)) _original.remove(t);
    if (i < index) index--;
    return true;
  }

  /// Removes the songs added with "Add to queue" that haven't played yet.
  bool clearQueued() {
    var removed = false;
    // Also those further down: going back a song leaves list songs before them.
    for (var k = _order.length - 1; k > index && index >= 0; k--) {
      if (!_queued[k]) continue;
      _order.removeAt(k);
      _queued.removeAt(k);
      removed = true;
    }
    return removed;
  }

  /// What is in it now, to tell later what was taken out.
  QueueContent get content => (order: [..._order], queued: [..._queued], original: [..._original]);

  /// What was there in [before] and is gone, each with the id of the song it
  /// came after.
  QueueCleared missingSince(QueueContent before) {
    List<(String?, int)> gone(List<Track> was, List<Track> now) {
      final out = <(String?, int)>[];
      var k = 0;
      for (var i = 0; i < was.length; i++) {
        if (k < now.length && identical(was[i], now[k])) {
          k++;
        } else {
          out.add((i == 0 ? null : was[i - 1].id, i));
        }
      }
      return out;
    }

    return (
      order: [for (final (after, i) in gone(before.order, _order)) (before.order[i], before.queued[i], after)],
      original: [for (final (after, i) in gone(before.original, _original)) (before.original[i], after)],
    );
  }

  /// Puts back what was cleared, each song after the one it came after, or
  /// next if that one has played. What was changed meanwhile stays.
  void bringBack(QueueCleared cleared) {
    var at = index + 1;
    for (final (track, queued, after) in cleared.order) {
      // Smart shuffle has been turned off since.
      if (_retiring && !queued && _suggested.contains(track.id)) continue;
      at = _placeAfter(_order, after, at);
      _order.insert(at, track);
      _queued.insert(at, queued);
      at++;
    }
    final original = [..._original];
    at = 0;
    for (final (track, after) in cleared.original) {
      at = _placeAfter(original, after, at);
      original.insert(at++, track);
    }
    _original = original;
  }

  /// The place after the song [id] in [list], looked for from just before
  /// [from] on; [from] itself when it isn't there.
  static int _placeAfter(List<Track> list, String? id, int from) {
    if (id == null) return from;
    final i = list.indexWhere((t) => t.id == id, max(0, from - 1));
    return i < 0 ? from : i + 1;
  }

  /// Moves the song at [from] so it ends up at [to] (both indexes in
  /// [order]); the current song keeps playing wherever it ends up.
  bool move(int from, int to) {
    if (from == to || from < 0 || from >= _order.length) return false;
    final cur = index;
    final t = _order.removeAt(from);
    final q = _queued.removeAt(from);
    final at = to.clamp(0, _order.length);
    _order.insert(at, t);
    _queued.insert(at, q);
    if (from == cur) {
      index = at;
    } else {
      var i = cur;
      if (from < i) i--;
      if (at <= i) i++;
      index = i;
    }
    return true;
  }

  /// Removes the rest of the album/playlist; songs added to the queue stay.
  bool clearUpNext() {
    if (index < 0) return false;
    // Cleared songs aren't to come back.
    _another();
    // Every one of them, also those that were moved further down.
    final waiting = this.waiting;
    _order = [..._order.sublist(0, index + 1), ...waiting];
    _queued = [..._queued.sublist(0, index + 1), ...List.filled(waiting.length, true)];
    // Forget the cleared songs, or turning shuffle off would bring them back.
    final left = {
      for (var k = 0; k < _order.length; k++)
        if (!_queued[k]) _order[k].id,
    };
    _original = _original.where((t) => left.contains(t.id)).toList();
    return true;
  }

  /// Shuffles the songs after the current one, or with [shuffle] false puts
  /// them back in the album/playlist's order. Songs added to the queue stay
  /// next, in their order. Returns false when there's no current song.
  bool reorder({required bool shuffle, Random? random}) {
    final cur = current;
    if (cur == null) return false;
    if (!shuffle) _retiring = true;
    final curQueued = _queued[index];
    // The list as it is now: they are like its other songs from here on.
    _kept.clear();
    // The playing song isn't one of the list's: queued by you, or suggested.
    final aside = curQueued || isSuggested(index);
    // Not only those right after the current song: going back to an earlier
    // one leaves songs of the album in between.
    final queued = waiting;
    List<Track> before = const [], after;
    if (shuffle) {
      after = [..._original];
      // One you queued is its own entry: the album's copy of the song stays.
      if (!curQueued) after.remove(cur);
      after.shuffle(random ?? Random());
    } else {
      // From one you queued, the album goes on after its song before that.
      var last = index;
      while (last >= 0 && (_queued[last] || isSuggested(last))) {
        last--;
      }
      final i = last < 0 ? -1 : _original.indexOf(_order[last]);
      before = i < 0 ? const [] : _original.sublist(0, aside ? i + 1 : i);
      after = i < 0 ? [..._original] : _original.sublist(i + 1);
    }
    _order = [...before, cur, ...queued, ...after];
    _queued = [
      for (final _ in before) false,
      curQueued,
      for (final _ in queued) true,
      for (final _ in after) false,
    ];
    index = before.length;
    return true;
  }

  /// More of what the queue was started from, found after it began. With
  /// [shuffle] it is mixed into what is still to come, else it goes at the
  /// end; songs already there (by id, or title and artist) are left out.
  bool mixIn(List<Track> more, {required bool shuffle, Random? random}) {
    if (current == null) return false;
    const key = nameKey;
    final ids = {for (final t in _order) t.id, for (final t in _original) t.id};
    final names = {for (final t in _order) key(t), for (final t in _original) key(t)};
    final add = [
      for (final t in more)
        if (ids.add(t.id) && names.add(key(t))) t,
    ];
    if (add.isEmpty) return false;
    final next = waiting;
    final rest = [for (var k = index + 1; k < _order.length; k++) if (!_queued[k]) _order[k], ...add];
    if (shuffle) rest.shuffle(random ?? Random());
    _original = [..._original, ...add];
    _order = [..._order.sublist(0, index + 1), ...next, ...rest];
    _queued = [..._queued.sublist(0, index + 1), for (final _ in next) true, for (final _ in rest) false];
    return true;
  }

  /// Swaps in an edited copy of a song wherever it appears.
  bool replaceTrack(Track track) {
    if (!_order.any((t) => t.id == track.id)) return false;
    _order = [for (final t in _order) t.id == track.id ? track : t];
    _original = [for (final t in _original) t.id == track.id ? track : t];
    return true;
  }

  /// For saving the session.
  Map<String, Object> toJson() => {
    'order': List<Track>.of(_order),
    'original': [for (final track in _original) track.id],
    'queued': [
      for (var i = 0; i < _queued.length; i++)
        if (_queued[i]) i,
    ],
    if (_suggested.isNotEmpty) 'suggested': _suggested.toList(),
    if (_kept.isNotEmpty) 'kept': _kept.toList(),
  };

  /// A saved queue ([toJson], with its 'index') without the files of a Jam's
  /// host: their address is only good during the Jam and holds its key. Null
  /// when the song it is on is one.
  Map<String, dynamic>? persistentJson() => current == null ? null : withoutJamFiles({...toJson(), 'index': index});

  static Map<String, dynamic>? withoutJamFiles(Map<String, dynamic> saved) {
    bool fromHost(Object? song) => switch (song) {
      final Track t => t.id,
      {'id': final String id} => id,
      final String id => id,
      _ => '',
    }.startsWith(Track.jamHostPrefix);
    final order = saved['order'];
    if (order is! List || !order.any(fromHost)) return saved;
    final index = saved['index'] as int? ?? 0;
    if (index < 0 || index >= order.length || fromHost(order[index])) return null;
    final queued = {...?(saved['queued'] as List?)};
    final kept = [for (var i = 0; i < order.length; i++) if (!fromHost(order[i])) i];
    return {
      ...saved,
      'order': [for (final i in kept) order[i]],
      'original': [for (final id in (saved['original'] as List? ?? const [])) if (!fromHost(id)) id],
      'queued': [for (final (at, i) in kept.indexed) if (queued.contains(i)) at],
      'index': kept.indexOf(index),
    };
  }

  /// Puts [next] wherever the song [id] is queued.
  void swap(String id, Track next) {
    if (_suggested.remove(id)) _suggested.add(next.id);
    if (_kept.remove(id)) _kept.add(next.id);
    for (final list in [_order, _original]) {
      for (var i = 0; i < list.length; i++) {
        if (list[i].id == id) list[i] = next;
      }
    }
  }

  /// Restores a saved queue ([toJson]) at [index]. Songs in [originalIds]
  /// that aren't in [order] are dropped; without any, every song not added
  /// to the queue counts as the original.
  void restore(List<Track> order, {required List<Object?> originalIds, required Set<int> queued, required int index, Iterable<Object?> suggested = const [], Iterable<Object?> kept = const []}) {
    _another();
    _retiring = false;
    _suggested
      ..clear()
      ..addAll([for (final id in suggested) '$id']);
    _kept
      ..clear()
      ..addAll([for (final id in kept) '$id']);
    final byId = {for (final t in order) t.id: t};
    _order = order;
    _original = [for (final id in originalIds) ?byId['$id']];
    _queued = [for (var k = 0; k < order.length; k++) queued.contains(k)];
    if (_original.isEmpty) {
      _original = [
        for (var k = 0; k < order.length; k++)
          if (!queued.contains(k) && !_suggested.contains(order[k].id)) order[k],
      ];
    }
    this.index = index;
  }
}
