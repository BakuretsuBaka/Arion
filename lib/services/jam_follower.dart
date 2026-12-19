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
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final JamPlayer player;

  /// This device's own copy of a song of the Jam; null when it has none.
  final Future<Track?> Function(JamTrack song) resolve;

  /// A song this device can't play (the host's own file, or one none of its
  /// sources has).
  final void Function(JamTrack song)? onUnavailable;
  final DateTime Function() _clock;

  /// Further apart than this from the host, and the song is moved.
  static const maxDrift = Duration(milliseconds: 1500);

  /// What this device's player does for a moment after a command isn't taken
  /// as its listener pausing.
  static const settle = Duration(milliseconds: 1500);

  bool _active = false;
  bool get active => _active;

  /// Set while a command of this follower is running.
  int _busy = 0;
  bool get busy => _busy > 0;

  JamTrack? _now;
  bool _hostPlaying = false;
  int _posMs = 0;
  DateTime _at = DateTime.fromMillisecondsSinceEpoch(0);
  String? _rendered;
  String? _failed;
  int _gen = 0;
  DateTime _quietUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// The listener paused this device: it stays silent until they resume.
  bool pausedForSelf = false;

  Duration get _expected => Duration(milliseconds: _posMs + (_hostPlaying ? _clock().difference(_at).inMilliseconds : 0));

  void start() {
    if (_active) return;
    _active = true;
    player.addListener(_onOwn);
    unawaited(_apply());
  }

  Future<void> stop() async {
    if (!_active) return;
    _active = false;
    _gen++;
    player.removeListener(_onOwn);
    final wasRendering = _rendered != null;
    _rendered = null;
    _failed = null;
    pausedForSelf = false;
    if (wasRendering && player.playing) await _run(player.pause);
  }

  /// What the host says is playing, as often as it changes.
  void onHost({JamTrack? now, required bool playing, required int positionMs}) {
    _now = now;
    _hostPlaying = playing;
    _posMs = positionMs;
    _at = _clock();
    unawaited(_apply());
  }

  /// The host's place in the song, now and then.
  void onPosition({required String id, required bool playing, required int positionMs}) {
    if (_now?.id != id) return;
    _hostPlaying = playing;
    _posMs = positionMs;
    _at = _clock();
    unawaited(_apply());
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
    final gen = ++_gen;
    final now = _now;
    if (now == null) {
      if (_rendered != null && player.playing) await _run(player.pause);
      _rendered = null;
      return;
    }
    if (pausedForSelf) return;
    if (_rendered != now.id) {
      final song = now.file ? null : await resolve(now);
      if (gen != _gen || !_active) return;
      if (song == null) {
        if (_failed != now.id) {
          _failed = now.id;
          onUnavailable?.call(now);
        }
        if (player.playing && _rendered != null) await _run(player.pause);
        _rendered = null;
        return;
      }
      _failed = null;
      _rendered = now.id;
      await _run(() => player.playQueue([song]));
      if (gen != _gen || !_active) return;
      await _run(() => player.seek(_expected));
      if (!_hostPlaying) await _run(player.pause);
      return;
    }
    if (_hostPlaying) {
      if (!player.playing) await _run(player.play);
      if (gen != _gen) return;
      final off = (player.position - _expected).abs();
      if (catchUp || off > maxDrift) await _run(() => player.seek(_expected));
    } else if (player.playing) {
      await _run(player.pause);
    }
  }
}
