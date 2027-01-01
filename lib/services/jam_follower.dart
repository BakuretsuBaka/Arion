import 'dart:async';

import '../core/track.dart';
import 'jam.dart';

/// "Listen on this device": plays the Jam's song here, at the host's place in
/// it. The host decides what plays and when; pausing here only silences this
/// device, and resuming catches up with where the host is by then.
class JamFollower {
  JamFollower({
    required this.player,
    required this.resolve,
    this.onUnavailable,
    this.onAvailable,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final JamPlayer player;

  /// This device's own copy of a song of the Jam; null when it has none.
  final Future<Track?> Function(JamTrack song) resolve;

  /// A song this device can't play (the host's own file, or one none of its
  /// sources has).
  final void Function(JamTrack song)? onUnavailable;

  /// A song is playing here after all.
  final void Function(JamTrack song)? onAvailable;
  final DateTime Function() _clock;

  /// Further apart than this from the host, and the song is moved.
  static const maxDrift = Duration(milliseconds: 1500);

  /// What this device's player does for a moment after a command isn't taken
  /// as its listener pausing.
  static const settle = Duration(milliseconds: 1500);

  /// How long this device leaves a song alone after finding none of its own
  /// copy; it doubles with each miss, up to [retryMost]. The host reports its
  /// place every few seconds, which must not search again each time.
  static const retryAfter = Duration(seconds: 30);
  static const retryMost = Duration(minutes: 5);

  bool _active = false;
  bool get active => _active;

  /// Set while a command of this follower is running.
  int _busy = 0;
  bool get busy => _busy > 0;

  JamTrack? _now;
  bool _hostPlaying = false;
  int _posMs = 0;
  double _hostRate = 1;
  DateTime _at = DateTime.fromMillisecondsSinceEpoch(0);
  String? _rendered;
  String? _failed;
  DateTime _retryAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _misses = 0;

  /// Changes when this follower stops or the host moves to another song, which
  /// ends whatever was being done for the earlier one. A new position of the
  /// same song doesn't.
  int _gen = 0;

  /// The one lookup running for the song the host is on.
  ({String id, Future<Track?> found})? _lookup;

  /// A song is being opened here; other changes wait for it and are applied
  /// after.
  bool _opening = false;
  DateTime _quietUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// The listener paused this device: it stays silent until they resume.
  bool pausedForSelf = false;

  Duration get _expected => Duration(milliseconds: _posMs + (_hostPlaying ? (_clock().difference(_at).inMilliseconds * _hostRate).round() : 0));

  void start() {
    if (_active) return;
    _active = true;
    player.addListener(_onOwn);
    unawaited(player.followJam(_hostRate));
    unawaited(_apply());
  }

  Future<void> stop() async {
    if (!_active) return;
    _active = false;
    _gen++;
    _lookup = null;
    player.removeListener(_onOwn);
    unawaited(player.followJam(null));
    final wasRendering = _rendered != null;
    _rendered = null;
    _failed = null;
    _misses = 0;
    pausedForSelf = false;
    // A song still opening is silenced when it is done (see [_apply]).
    if (wasRendering && !_opening && player.playing) await _run(player.pause);
  }

  /// What the host says is playing, as often as it changes.
  void onHost({JamTrack? now, required bool playing, required int positionMs, double rate = 1}) {
    if (_now?.id != now?.id) {
      _gen++;
      _misses = 0;
      _sleepNow();
    } else if (_startsOver(positionMs)) {
      _sleepNow();
    }
    _now = now;
    _setRate(rate);
    _hostPlaying = playing;
    _posMs = positionMs;
    _at = _clock();
    unawaited(_apply());
  }

  /// The host's place in the song, now and then.
  void onPosition({required String id, required bool playing, required int positionMs, double rate = 1}) {
    if (_now?.id != id) return;
    if (_startsOver(positionMs)) _sleepNow();
    _setRate(rate);
    _hostPlaying = playing;
    _posMs = positionMs;
    _at = _clock();
    unawaited(_apply());
  }

  /// The host went from the song's end to its start: it plays once more, as
  /// with "Repeat one".
  bool _startsOver(int positionMs) {
    final length = _now?.durationMs;
    return length != null && positionMs < 10000 && _expected.inMilliseconds > length - 10000 && positionMs < _expected.inMilliseconds - 5000;
  }

  /// The sleep timer was set to this song's end: silent from here on.
  void _sleepNow() {
    if (_rendered != null && player.takeSleep()) {
      pausedForSelf = true;
      if (player.playing) unawaited(_run(player.pause));
    }
  }

  void _setRate(double rate) {
    if (rate == _hostRate) return;
    _hostRate = rate;
    if (_active) unawaited(player.followJam(rate));
  }

  /// Told once, and left alone for a while.
  void _cantPlay(JamTrack now) {
    final wait = retryAfter * (1 << (_misses < 4 ? _misses : 4));
    _misses++;
    _retryAt = _clock().add(wait > retryMost ? retryMost : wait);
    if (_failed != now.id) {
      _failed = now.id;
      onUnavailable?.call(now);
    }
  }

  Future<void> _run(Future<void> Function() job) async {
    _busy++;
    try {
      await job();
    } finally {
      _busy--;
      _quietUntil = _clock().add(settle);
    }
  }

  /// The listener's own pause or resume, as opposed to ours.
  void _onOwn() {
    if (!_active || busy || _rendered == null || _clock().isBefore(_quietUntil)) return;
    final length = _now?.durationMs;
    final ended = length != null && player.position.inMilliseconds >= length - 2500;
    if (!pausedForSelf && _hostPlaying && !player.playing && !ended) {
      pausedForSelf = true;
    } else if (pausedForSelf && player.playing) {
      pausedForSelf = false;
      // Back in with whatever the host is playing by now.
      if (_now?.id != _rendered) _rendered = null;
      unawaited(_apply(catchUp: true));
    }
  }

  Future<void> _apply({bool catchUp = false}) async {
    if (!_active) return;
    // Wait for the song being opened; it applies the latest place itself and
    // then looks again.
    if (_opening) return;
    final gen = _gen;
    final now = _now;
    if (now == null) {
      if (_rendered != null && player.playing) await _run(player.pause);
      _rendered = null;
      return;
    }
    if (pausedForSelf) return;
    if (_rendered != now.id) {
      // A song not found a moment ago is not searched for again yet.
      if (_failed == now.id && _clock().isBefore(_retryAt)) return;
      // One lookup per song, however often the host reports its place.
      final lookup = _lookup?.id == now.id ? _lookup! : (_lookup = (id: now.id, found: resolve(now)));
      final song = await lookup.found;
      if (gen != _gen || !_active) return;
      // Many reports wait for one lookup; only the first acts on what it found.
      if (_lookup != lookup) return;
      _lookup = null;
      if (_rendered == now.id || _opening) return;
      if (song == null) {
        _cantPlay(now);
        if (player.playing && _rendered != null) await _run(player.pause);
        _rendered = null;
        return;
      }
      // Paused while it was looked for: it stays silent.
      if (pausedForSelf) return;
      _rendered = now.id;
      _opening = true;
      try {
        // Alone: nothing queued on this device plays in the host's place.
        await _run(() => player.playQueue([song], alone: true));
        // The player can refuse it (a blocked artist, offline): what plays is
        // then still the song before, not to be taken for the host's.
        if (_active && player.current?.id != song.id && !player.queue.any((t) => t.id == song.id)) {
          _rendered = null;
          _cantPlay(now);
          if (player.playing) await _run(player.pause);
          return;
        }
        if (!_active) {
          // Left while it was opening: it must not start playing now.
          if (player.current?.id == song.id) await _run(player.pause);
          return;
        }
        if (gen == _gen) {
          _failed = null;
          _misses = 0;
          onAvailable?.call(now);
          if (!song.isRadio) await _run(() => player.seek(_expected));
          if (!_hostPlaying) await _run(player.pause);
        }
      } finally {
        _opening = false;
      }
      // The host may have moved on meanwhile.
      if (_active) unawaited(_apply());
      return;
    }
    if (_hostPlaying) {
      if (!player.playing) await _run(player.play);
      if (gen != _gen) return;
      // A station has no place to be at.
      if (player.current?.isRadio ?? false) return;
      final off = (player.position - _expected).abs();
      if (catchUp || off > maxDrift) await _run(() => player.seek(_expected));
    } else {
      if (player.playing) await _run(player.pause);
      // Moved while paused: here too, so that it goes on from the right place.
      if (gen != _gen || (player.current?.isRadio ?? false)) return;
      if ((player.position - _expected).abs() > maxDrift) await _run(() => player.seek(_expected));
    }
  }
}
