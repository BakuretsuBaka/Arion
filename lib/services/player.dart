import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import '../core/track.dart';
import '../sources/resolver.dart';
import 'user_library.dart' show UserLibrary;

enum LoopMode { off, all, one }

/// Playback and the play queue.
///
/// The queue lives here; media_kit only ever holds the song that is playing.
/// Online songs are resolved to a stream link when they are about to play
/// (and the next one is fetched in the background), so starting an album
/// never waits for every song's link, and tapping another song stops the old
/// one straight away.
class PlayerService extends ChangeNotifier {
  PlayerService(this.user, this.resolver) {
    _subs.addAll([
      _player.stream.playing.listen((v) {
        playing = v;
        notifyListeners();
      }),
      _player.stream.position.listen((v) {
        position = v;
        notifyListeners();
      }),
      _player.stream.duration.listen((v) {
        duration = v;
        notifyListeners();
      }),
      _player.stream.buffering.listen((v) {
        buffering = v || _loading;
        notifyListeners();
      }),
      _player.stream.completed.listen((done) {
        if (done && !_loading) _onCompleted();
      }),
      _player.stream.error.listen(_onError),
    ]);
  }

  /// Used to play downloaded copies instead of streaming.
  final UserLibrary user;
  final StreamResolver resolver;
  final Player _player = Player(configuration: const PlayerConfiguration(title: 'Arion'));
  final List<StreamSubscription> _subs = [];

  List<Track> _original = [];
  List<Track> _order = [];
  int index = -1;
  bool playing = false;
  bool buffering = false;
  bool shuffle = false;
  LoopMode repeat = LoopMode.off;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  double volume = 100;
  String? lastError;

  /// What the queue was started from ("Liked Songs", an album, …), shown as
  /// "Playing from" on the Now Playing screen like Spotify.
  String? playingFrom;

  /// Bumped on every song change so a slow link lookup can't start a song
  /// the user has already skipped past.
  int _generation = 0;
  bool _loading = false;
  bool _retried = false;

  /// Resolved links, kept for a while (Musify's expire after about an hour).
  final Map<String, (Media, DateTime)> _links = {};
  static const _linkTtl = Duration(minutes: 20);

  List<Track> get queue => List.unmodifiable(_order);
  Track? get current => index >= 0 && index < _order.length ? _order[index] : null;
  bool get hasNext => index < _order.length - 1 || (repeat == LoopMode.all && _order.isNotEmpty);

  /// Songs after the current one.
  List<Track> get upNext => index < 0 ? const [] : _order.sublist(min(index + 1, _order.length));

  Future<Media> _media(Track t, {bool fresh = false}) async {
    final cached = _links[t.id];
    if (!fresh && cached != null && DateTime.now().difference(cached.$2) < _linkTtl) return cached.$1;
    final r = await resolver.resolve(t);
    final media = Media(r.url, httpHeaders: r.headers);
    if (resolver.needsResolve(t)) _links[t.id] = (media, DateTime.now());
    return media;
  }

  /// Starts the song at [i] in the queue.
  Future<void> _playAt(int i, {bool fresh = false}) async {
    if (i < 0 || i >= _order.length) return;
    final gen = ++_generation;
    index = i;
    lastError = null;
    position = Duration.zero;
    duration = _order[i].duration ?? Duration.zero;
    _loading = true;
    buffering = true;
    notifyListeners();
    // Silence the old song now instead of when the new link is ready.
    unawaited(_player.stop());
    final t = _order[i];
    try {
      final media = await _media(t, fresh: fresh);
      if (gen != _generation) return;
      await _player.open(media);
      _loading = false;
      if (!fresh) _retried = false;
      user.addRecent(t);
      _prefetch();
    } catch (e) {
      if (gen != _generation) return;
      _loading = false;
      buffering = false;
      lastError = _explain(t, '$e');
      notifyListeners();
      // Skip songs that can't be played, like Spotify does.
      Future.delayed(const Duration(seconds: 2), () {
        if (gen == _generation && index < _order.length - 1) _playAt(index + 1);
      });
    }
    notifyListeners();
  }

  /// Fetch the next song's link in the background so it starts instantly.
  void _prefetch() {
    final n = index + 1;
    if (n < _order.length && resolver.needsResolve(_order[n])) {
      _media(_order[n]).ignore();
    }
  }

  void _onCompleted() {
    if (repeat == LoopMode.one) {
      _playAt(index);
    } else if (index < _order.length - 1) {
      _playAt(index + 1);
    } else if (repeat == LoopMode.all && _order.isNotEmpty) {
      _playAt(0);
    }
  }

  String _explain(Track t, String e) => t.origin == TrackOrigin.musify
      ? 'Couldn’t reach Musify’s audio server. A VPN or network filter can block it — try turning the VPN off. ($e)'
      : 'Couldn’t play this song: $e';

  /// Links expire; on a playback error fetch a fresh one once, then give up.
  Future<void> _onError(String e) async {
    final t = current;
    if (t == null || _loading) return;
    if (resolver.needsResolve(t) && !_retried) {
      _retried = true;
      _links.remove(t.id);
      final at = position;
      await _playAt(index, fresh: true);
      if (at > Duration.zero) await _player.seek(at);
      return;
    }
    lastError = _explain(t, e);
    notifyListeners();
  }

  Future<void> playQueue(List<Track> tracks, {int start = 0, bool shuffled = false, String? from}) async {
    if (tracks.isEmpty) return;
    playingFrom = from;
    tracks = tracks.map(user.resolve).toList();
    final first = tracks[start.clamp(0, tracks.length - 1)];
    final playable = tracks.where((t) => t.isPlayable).toList();
    if (playable.isEmpty) return;
    _original = playable;
    shuffle = shuffled;
    if (shuffled) {
      _order = [...playable]..shuffle(Random());
      if (start > 0 && _order.remove(first)) _order.insert(0, first);
    } else {
      _order = [...playable];
    }
    await _playAt(shuffled ? 0 : max(0, _order.indexOf(first)));
  }

  Future<void> playOne(Track t) => playQueue([t]);

  /// Adds songs after the current one ([next]) or at the end of the queue.
  void addToQueue(Track t, {bool next = false}) => addAllToQueue([t], next: next);

  void addAllToQueue(List<Track> tracks, {bool next = false}) {
    final add = tracks.map(user.resolve).where((t) => t.isPlayable).toList();
    if (add.isEmpty) return;
    if (_order.isEmpty) {
      playQueue(add);
      return;
    }
    _original.addAll(add);
    if (next) {
      _order.insertAll(index + 1, add);
    } else {
      _order.addAll(add);
    }
    if (next) _prefetch();
    notifyListeners();
  }

  void removeAt(int i) {
    if (i == index || i < 0 || i >= _order.length) return;
    _original.remove(_order.removeAt(i));
    if (i < index) index--;
    notifyListeners();
  }

  /// Moves a queue entry (indexes as in [queue]).
  void move(int from, int to) {
    if (from == to || from < 0 || from >= _order.length) return;
    final cur = current;
    final t = _order.removeAt(from);
    _order.insert(to.clamp(0, _order.length), t);
    index = cur == null ? index : _order.indexOf(cur);
    notifyListeners();
  }

  /// Removes everything after the current song.
  void clearUpNext() {
    if (index < 0) return;
    _order = _order.sublist(0, index + 1);
    notifyListeners();
  }

  Future<void> jumpTo(int i) => _playAt(i);

  Future<void> toggle() async {
    if (current == null) return;
    // After the queue ended, play starts the last song again.
    if (!playing && _player.state.completed) return _playAt(index);
    await _player.playOrPause();
  }

  Future<void> seek(Duration d) => _player.seek(d);

  Future<void> setVolume(double v) async {
    volume = v.clamp(0, 100);
    await _player.setVolume(volume);
    notifyListeners();
  }

  Future<void> next() async {
    if (index < _order.length - 1) {
      await _playAt(index + 1);
    } else if (repeat == LoopMode.all && _order.isNotEmpty) {
      await _playAt(0);
    }
  }

  Future<void> previous() async {
    if (position > const Duration(seconds: 3) || index <= 0) {
      await _player.seek(Duration.zero);
    } else {
      await _playAt(index - 1);
    }
  }

  void cycleRepeat() {
    repeat = LoopMode.values[(repeat.index + 1) % LoopMode.values.length];
    notifyListeners();
  }

  /// Shuffles the songs after the current one (or restores their order).
  void toggleShuffle() {
    shuffle = !shuffle;
    final cur = current;
    if (cur != null) {
      if (shuffle) {
        final rest = [..._original]..remove(cur);
        rest.shuffle(Random());
        _order = [cur, ...rest];
      } else {
        _order = [..._original];
      }
      index = _order.indexOf(cur);
      _prefetch();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }
}
