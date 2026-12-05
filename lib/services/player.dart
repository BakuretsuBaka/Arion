import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import '../core/track.dart';
import '../sources/resolver.dart';
import 'user_library.dart' show UserLibrary;

enum LoopMode { off, all, one }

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
        buffering = v;
        notifyListeners();
      }),
      // media_kit's playlist mirrors _order one-to-one (we shuffle ourselves).
      _player.stream.playlist.listen((pl) {
        if (pl.medias.isEmpty || pl.index == index) return;
        index = pl.index;
        lastError = null;
        notifyListeners();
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
  String? lastError;
  bool _recovering = false;

  List<Track> get queue => _order;
  Track? get current => index >= 0 && index < _order.length ? _order[index] : null;

  Future<Media> _media(Track t) async {
    try {
      final r = await resolver.resolve(t);
      return Media(r.url, httpHeaders: r.headers);
    } catch (e) {
      lastError = '$e';
      notifyListeners();
      // Keep queue positions aligned; this entry fails and the error handler skips it.
      return Media('arion-unavailable://${Uri.encodeComponent(t.id)}');
    }
  }

  Future<List<Media>> _medias(List<Track> tracks) => Future.wait(tracks.map(_media));

  /// Signed links (Musify) expire; on a playback error, fetch a fresh one once.
  Future<void> _onError(String e) async {
    final t = current;
    if (t != null && resolver.needsResolve(t) && !_recovering) {
      _recovering = true;
      try {
        final i = index;
        final fresh = await _media(t);
        await _player.remove(i);
        await _player.add(fresh);
        await _player.move(_order.length - 1, i);
        await _player.jump(i);
        return;
      } catch (_) {
        // fall through to reporting
      } finally {
        Future.delayed(const Duration(seconds: 5), () => _recovering = false);
      }
    }
    lastError = t != null && t.origin == TrackOrigin.musify
        ? 'Couldn’t reach Musify’s audio server. A VPN or network filter can block it — try turning the VPN off. ($e)'
        : e;
    notifyListeners();
  }

  Future<void> playQueue(List<Track> tracks, {int start = 0, bool shuffled = false}) async {
    if (tracks.isEmpty) return;
    tracks = tracks.map(user.resolve).toList();
    final first = tracks[start.clamp(0, tracks.length - 1)];
    final playable = tracks.where((t) => t.isPlayable).toList();
    if (playable.isEmpty) return;
    _original = playable;
    shuffle = shuffled;
    _order = shuffled ? ([...playable]..shuffle(Random())) : [...playable];
    index = shuffled ? 0 : max(0, _order.indexOf(first));
    lastError = null;
    buffering = true;
    notifyListeners();
    await _player.open(Playlist(await _medias(_order), index: index));
    notifyListeners();
  }

  Future<void> playOne(Track t) => playQueue([t]);

  Future<void> addToQueue(Track t, {bool next = false}) async {
    t = user.resolve(t);
    if (!t.isPlayable) return;
    if (_order.isEmpty) return playOne(t);
    final media = await _media(t);
    _original.add(t);
    if (next) {
      final at = index + 1;
      _order.insert(at, t);
      await _player.add(media);
      await _player.move(_order.length - 1, at);
    } else {
      _order.add(t);
      await _player.add(media);
    }
    notifyListeners();
  }

  Future<void> removeAt(int i) async {
    if (i == index) return;
    _order.removeAt(i);
    if (i < index) index--;
    await _player.remove(i);
    notifyListeners();
  }

  Future<void> jumpTo(int i) => _player.jump(i);
  Future<void> toggle() => _player.playOrPause();
  Future<void> seek(Duration d) => _player.seek(d);

  Future<void> next() async {
    if (index < _order.length - 1) {
      await _player.next();
    } else if (repeat == LoopMode.all && _order.isNotEmpty) {
      await _player.jump(0);
    }
  }

  Future<void> previous() async {
    if (position > const Duration(seconds: 3) || index == 0) {
      await _player.seek(Duration.zero);
    } else {
      await _player.previous();
    }
  }

  Future<void> cycleRepeat() async {
    repeat = LoopMode.values[(repeat.index + 1) % LoopMode.values.length];
    await _player.setPlaylistMode(switch (repeat) {
      LoopMode.off => PlaylistMode.none,
      LoopMode.all => PlaylistMode.loop,
      LoopMode.one => PlaylistMode.single,
    });
    notifyListeners();
  }

  Future<void> toggleShuffle() async {
    final cur = current;
    shuffle = !shuffle;
    if (cur == null) {
      notifyListeners();
      return;
    }
    final pos = position;
    final wasPlaying = playing;
    if (shuffle) {
      final rest = [..._original]..remove(cur);
      rest.shuffle(Random());
      _order = [cur, ...rest];
    } else {
      _order = [..._original];
    }
    index = _order.indexOf(cur);
    await _player.open(Playlist(await _medias(_order), index: index), play: wasPlaying);
    await _player.seek(pos);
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
