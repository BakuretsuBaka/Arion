import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import '../core/play_context.dart';
import '../core/track.dart';
import 'jam.dart';
import 'snapshot_writer.dart';
import '../sources/resolver.dart';
import 'user_library.dart' show UserLibrary;

enum LoopMode { off, all, one }

/// Resampling keeps the five EQ bands valid for low sample rate files.
String audioFilterGraph({required bool normalize, List<int>? eq}) {
  final bands = const [60, 230, 910, 3600, 14000];
  final parts = [
    if (eq != null && eq.length == bands.length)
      for (var i = 0; i < 5; i++)
        if (eq[i] != 0)
          'equalizer=f=${bands[i]}:t=o:w=1.5:g=${eq[i].clamp(-12, 12)}',
    if (normalize) 'loudnorm=I=-14:TP=-1.5:LRA=11',
  ];
  // The top band is above Nyquist for some radio and low-rate audio.
  return parts.isEmpty
      ? ''
      : 'lavfi=[aresample=48000,${parts.join(',')},aresample=48000]';
}

/// Playback and the play queue.
///
/// The queue lives here; media_kit only ever holds the song that is playing.
/// Online songs are resolved to a stream link when they are about to play
/// (and the next one is fetched in the background), so starting an album
/// never waits for every song's link, and tapping another song stops the old
/// one straight away.
class PlayerService extends ChangeNotifier implements JamPlayer {
  PlayerService(this.user, this.resolver) {
    _subs.addAll([
      _player.stream.playing.listen((v) {
        if (playing == v) return;
        playing = v;
        _updateSessionTimer();
        notifyListeners();
      }),
      _player.stream.position.listen((v) {
        position = v;
        if (fadeSeconds > 0 || _fade != 1) _updateFade();
      }),
      _player.stream.duration.listen((v) {
        if (duration == v) return;
        duration = v;
        notifyListeners();
      }),
      _player.stream.buffering.listen((v) {
        final next = v || _loading;
        if (buffering == next) return;
        buffering = next;
        notifyListeners();
      }),
      _player.stream.completed.listen((done) {
        if (done && !_loading) _onCompleted();
      }),
      _player.stream.error.listen(_onError),
    ]);
    // Reconnect when a stream drops for a moment (slow servers such as
    // archive.org) instead of stopping the song.
    final native = _player.platform;
    if (native is NativePlayer) {
      native
          .setProperty(
            'stream-lavf-o',
            'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=10',
          )
          .ignore();
    }
  }

  /// "tcp: ffurl_read returned …", "Connection reset", timeouts: the network
  /// stuttered. The player usually recovers by itself.
  static bool _isNetworkHiccup(String e) => RegExp(
    r'ffurl_read|tcp:|tls:|connection reset|timed out|timeout|reconnect|end of file|broken pipe',
    caseSensitive: false,
  ).hasMatch(e);

  /// Supplies a durable album cover for system media controls.
  String? Function(Track)? cachedArtwork;
  int coverVersion = 0;
  void refreshArtwork() {
    coverVersion++;
    notifyListeners();
  }

  /// Used to play downloaded copies instead of streaming.
  final UserLibrary user;
  final StreamResolver resolver;
  final Player _player = Player(
    configuration: const PlayerConfiguration(title: 'Arion'),
  );
  final List<StreamSubscription> _subs = [];

  /// What the queue was started from (album, playlist, …) in its own order.
  /// Songs added with "Add to queue" aren't part of it.
  List<Track> _original = [];
  List<Track> _order = [];

  /// For each entry of [_order]: true if the user added it to the queue.
  /// Like Spotify, those play before the rest of the album/playlist,
  /// in the order they were added.
  List<bool> _queued = [];
  @override
  int index = -1;
  @override
  bool playing = false;
  bool buffering = false;
  bool shuffle = false;
  LoopMode repeat = LoopMode.off;
  final _position = ValueNotifier(Duration.zero);
  ValueListenable<Duration> get positionListenable => _position;
  Duration get position => _position.value;
  set position(Duration value) => _position.value = value;
  Duration duration = Duration.zero;
  double volume = 100;
  String? lastError;

  /// For radio: what the station says is playing right now (the stream's
  /// "Artist - Title"), or null when it doesn't say.
  String? liveTitle;
  Timer? _liveTimer;

  /// Called when a radio station starts (Radio Browser counts plays).
  void Function(Track station)? onStationStarted;

  static const _unavailableOffline = 'This song isn’t available offline.';
  bool _offlineMode = false;
  bool get offlineMode => _offlineMode;
  bool canPlay(Track track) =>
      _offlineMode ? user.playableFile(track) != null : track.isPlayable;

  void setOfflineMode(bool value) {
    if (_offlineMode == value) return;
    _offlineMode = value;
    if (!value && lastError == _unavailableOffline) lastError = null;
    final track = current;
    if (value && track != null && !_needsOpen && (_loading || !_playingFile)) {
      final wasPlaying = playing || _loading;
      ++_generation;
      _loading = false;
      buffering = false;
      _resumeAt = position;
      _needsOpen = true;
      unawaited(_player.stop());
      if (user.playableFile(track) == null) {
        lastError = _unavailableOffline;
      } else if (wasPlaying) {
        unawaited(_playAt(index));
      }
    }
    notifyListeners();
  }

  /// Replace a track in the current queue after its tags have been edited.
  void refreshTrack(Track track) {
    if (!_order.any((t) => t.id == track.id)) return;
    _order = [for (final t in _order) t.id == track.id ? track : t];
    _savedQueue = null;
    _original = [for (final t in _original) t.id == track.id ? track : t];
    _saveSession();
    notifyListeners();
  }

  bool _playingFile = false;

  /// Skip to the next song when one can't be played (Settings → Playback).
  bool autoSkip = true;

  /// Where the queue is saved so the next launch can pick up where you left
  /// off (Settings → Playback → Resume where you left off). Null = off.
  File? sessionFile;
  Timer? _sessionTimer;
  Timer? _sessionSave;
  int? _queueSnapshotId;
  final _sessionWriter = SnapshotWriter();
  Map<String, Object>? _savedQueue;

  /// Restored from the last session but not loaded into the player yet:
  /// pressing play opens it at [_resumeAt].
  bool _needsOpen = false;
  Duration? _resumeAt;

  /// What the queue was started from ("Liked Songs", an album, …), shown as
  /// "Playing from" on the Now Playing screen like Spotify.
  String? playingFrom;

  /// The album / playlist the queue was started from, for Recently played.
  PlayContext? playingContext;

  /// Bumped on every song change so a slow link lookup can't start a song
  /// the user has already skipped past.
  int _generation = 0;
  bool _loading = false;
  bool _retried = false;

  /// Resolved links, kept for a while (Musify's expire after about an hour).
  final Map<String, (Media, DateTime)> _links = {};
  static const _linkTtl = Duration(minutes: 20);

  @override
  List<Track> get queue => List.unmodifiable(_order);
  @override
  int get queueLength => _order.length;
  @override
  Track? get current =>
      index >= 0 && index < _order.length ? _order[index] : null;
  bool get hasNext => _nextPlayable() != null;

  int? _nextPlayable() {
    if (index < 0) return null;
    final limit = repeat == LoopMode.all
        ? _order.length
        : _order.length - index - 1;
    for (var step = 1; step <= limit; step++) {
      final i = (index + step) % _order.length;
      if (canPlay(_order[i])) return i;
    }
    return null;
  }

  /// Songs after the current one.
  Track trackAt(int queueIndex) => _order[queueIndex];

  int get upNextCount => index < 0 ? 0 : max(0, _order.length - index - 1);

  Track? get firstUpNext => upNextCount == 0 ? null : _order[index + 1];

  @override
  List<Track> get upNext =>
      index < 0 ? const [] : _order.sublist(min(index + 1, _order.length));

  /// How many of [upNext] (from the start) were added with "Add to queue".
  int get queuedCount {
    var n = 0;
    for (var k = index + 1; k < _order.length && _queued[k]; k++) {
      n++;
    }
    return n;
  }

  Future<Media> _media(Track t, {bool fresh = false}) async {
    final file = user.playableFile(t);
    if (file != null) return Media(file);
    if (_offlineMode) throw const FileSystemException(_unavailableOffline);
    // Queue snapshots can still carry the path of a deleted download.
    if (!t.isLocal && t.path != null) {
      final original = user.stored(t.id);
      if (original == null || original.path != null || !original.isPlayable) {
        throw const FileSystemException('The downloaded file is missing.');
      }
      t = original;
    }
    final cached = _links[t.id];
    if (!fresh &&
        cached != null &&
        DateTime.now().difference(cached.$2) < _linkTtl) {
      return cached.$1;
    }
    final r = await resolver.resolve(t);
    final media = Media(r.url, httpHeaders: r.headers);
    if (resolver.needsResolve(t)) _links[t.id] = (media, DateTime.now());
    return media;
  }

  /// Starts the song at [i] in the queue.
  Future<void> _playAt(int i, {bool fresh = false, bool play = true}) async {
    if (i < 0 || i >= _order.length) return;
    if (!canPlay(_order[i])) {
      lastError = _unavailableOffline;
      notifyListeners();
      return;
    }
    if (i != index) _resumeAt = null;
    _needsOpen = false;
    final gen = ++_generation;
    index = i;
    lastError = null;
    liveTitle = null;
    position = Duration.zero;
    duration = _order[i].duration ?? Duration.zero;
    _loading = true;
    buffering = true;
    notifyListeners();
    // Silence the old song now instead of when the new link is ready.
    unawaited(_player.stop());
    final t = _order[i];
    try {
      final local = user.playableFile(t) != null;
      final media = await _media(t, fresh: fresh);
      if (gen != _generation) return;
      _playingFile = local;
      await _player.open(media, play: play);
      if (gen != _generation) return;
      final resume = _resumeAt;
      _resumeAt = null;
      if (resume != null && resume > Duration.zero) await _player.seek(resume);
      _loading = false;
      if (!fresh) _retried = false;
      final ctx = playingContext;
      if (t.isRadio) {
        user.addRecentStation(t);
        onStationStarted?.call(t);
        _watchLiveTitle(gen);
      } else if (ctx != null && !(i < _queued.length && _queued[i])) {
        user.addRecentContext(ctx, _original);
      } else {
        user.addRecent(t);
      }
      _prefetch();
    } catch (e) {
      if (gen != _generation) return;
      if (await _recoverAudioEffects('$e') || gen != _generation) return;
      _loading = false;
      buffering = false;
      lastError = _explain(t, '$e');
      notifyListeners();
      // Skip songs that can't be played, like Spotify does.
      Future.delayed(const Duration(seconds: 2), () {
        if (autoSkip && gen == _generation && index < _order.length - 1) next();
      });
    }
    notifyListeners();
  }

  /// Radio streams send the title that's on air (ICY metadata); read it
  /// every few seconds while the station plays.
  void _watchLiveTitle(int gen) {
    _liveTimer?.cancel();
    final native = _player.platform;
    if (native is! NativePlayer) return;
    Future<void> read() async {
      if (gen != _generation || !(current?.isRadio ?? false)) {
        _liveTimer?.cancel();
        return;
      }
      String v = '';
      try {
        v = (await native.getProperty('metadata/by-key/icy-title')).trim();
      } catch (_) {}
      final title = v.isEmpty || v == '-' ? null : v;
      if (title != liveTitle && gen == _generation) {
        liveTitle = title;
        notifyListeners();
      }
    }

    read();
    _liveTimer = Timer.periodic(const Duration(seconds: 5), (_) => read());
  }

  /// Fetch the next song's link in the background so it starts instantly.
  void _prefetch() {
    final n = index + 1;
    if (!_offlineMode &&
        n < _order.length &&
        resolver.needsResolve(_order[n])) {
      _media(_order[n]).ignore();
    }
  }

  // Sleep timer: stops after a set time, or when the current song ends.
  Timer? _sleepTimer;
  DateTime? sleepAt;
  bool sleepAfterSong = false;
  bool get sleepActive => sleepAt != null || sleepAfterSong;

  void setSleepTimer(Duration? after, {bool endOfSong = false}) {
    _sleepTimer?.cancel();
    sleepAt = after == null ? null : DateTime.now().add(after);
    sleepAfterSong = endOfSong;
    if (after != null) {
      _sleepTimer = Timer(after, () {
        sleepAt = null;
        pause();
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void _onCompleted() {
    if (sleepAfterSong) {
      sleepAfterSong = false;
      notifyListeners();
      return;
    }
    if (repeat == LoopMode.one) {
      _playAt(index);
    } else {
      next();
    }
  }

  String _explain(Track t, String e) {
    if (t.origin == TrackOrigin.musify) {
      return 'Couldn’t reach Musify’s audio server. A VPN or network filter can block it — try turning the VPN off. ($e)';
    }
    if (t.origin == TrackOrigin.archive &&
        !(resolver.archive?.signedIn ?? false) &&
        user.downloadedPath(t) == null) {
      return 'Couldn’t play this song. Some archive.org items only play for signed-in members: '
          'sign in under Settings → Sources → archive.org account. ($e)';
    }
    return 'Couldn’t play this song: $e';
  }

  /// Links expire; on a playback error fetch a fresh one once, then give up.
  Future<void> _onError(String e) async {
    final t = current;
    final generation = _generation;
    if (t == null ||
        await _recoverAudioEffects(e) ||
        generation != _generation ||
        _loading) {
      return;
    }
    // Mid-song network hiccup: give the player a few seconds to recover.
    // Only if the song really stalled, reopen it where it stopped.
    if (!_offlineMode &&
        !_playingFile &&
        _isNetworkHiccup(e) &&
        position > Duration.zero) {
      final gen = _generation;
      final at = position;
      await Future.delayed(const Duration(seconds: 5));
      if (gen != _generation || position > at + const Duration(seconds: 1)) {
        return;
      }
      if (!_retried) {
        _retried = true;
        _links.remove(t.id);
        await _playAt(index, fresh: true);
        if (at > Duration.zero) await _player.seek(at);
        return;
      }
    }
    if (!_offlineMode &&
        !_playingFile &&
        resolver.needsResolve(t) &&
        !_retried) {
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

  /// Plays [tracks]. [start] is the song that was tapped (it plays first,
  /// also when shuffling); without it Play starts at the top, or anywhere
  /// when shuffle is on.
  @override
  Future<void> playQueue(
    List<Track> tracks, {
    int? start,
    bool? shuffled,
    String? from,
    PlayContext? context,
  }) async {
    if (tracks.isEmpty) return;
    // Like Spotify, shuffle is a mode: new queues follow it unless told otherwise.
    shuffled ??= shuffle;
    tracks = tracks.map(user.resolveForDisplay).toList();
    final first = tracks[(start ?? 0).clamp(0, tracks.length - 1)];
    final tappedCanPlay = !_offlineMode || start == null || canPlay(first);
    final playable = tracks
        .where(
          (track) => _offlineMode
              ? (start != null && identical(track, first)
                    ? tappedCanPlay
                    : user.playableFileForDisplay(track) != null)
              : track.isPlayable,
        )
        .toList();
    final order = [...playable];
    if (shuffled) {
      order.shuffle(Random());
      if (start != null && order.remove(first)) order.insert(0, first);
    }
    final preferred = shuffled ? 0 : max(0, order.indexOf(first));
    final ready = !tappedCanPlay || order.isEmpty
        ? -1
        : _offlineMode && start == null
        ? order.indexWhere(canPlay, preferred)
        : preferred;
    if (ready < 0) {
      if (_offlineMode) {
        lastError = _unavailableOffline;
        notifyListeners();
      }
      return;
    }
    playingFrom = from;
    playingContext = context;
    _original = playable;
    shuffle = shuffled;
    _order = order;
    _queued = List.filled(_order.length, false, growable: true);
    _savedQueue = null;
    await _playAt(ready);
  }

  Future<void> playOne(Track t) => playQueue([t]);

  /// Adds songs to the queue like Spotify: after anything already added to
  /// the queue but before the rest of the album/playlist. [next] puts them
  /// first instead ("Play next").
  @override
  void addToQueue(Track t, {bool next = false}) =>
      addAllToQueue([t], next: next);

  void addAllToQueue(List<Track> tracks, {bool next = false}) {
    final add = tracks.map(user.resolve).where(canPlay).toList();
    if (add.isEmpty) return;
    if (_order.isEmpty) {
      playQueue(add);
      return;
    }
    final at = index + 1 + (next ? 0 : queuedCount);
    _order.insertAll(at, add);
    _queued.insertAll(at, List.filled(add.length, true));
    _savedQueue = null;
    if (at == index + 1) _prefetch();
    notifyListeners();
  }

  @override
  void removeAt(int i) {
    if (i == index || i < 0 || i >= _order.length) return;
    final t = _order.removeAt(i);
    if (!_queued.removeAt(i)) _original.remove(t);
    _savedQueue = null;
    if (i < index) index--;
    notifyListeners();
  }

  /// Removes the songs added with "Add to queue" that haven't played yet.
  void clearQueued() {
    final n = queuedCount;
    if (n == 0) return;
    _order.removeRange(index + 1, index + 1 + n);
    _queued.removeRange(index + 1, index + 1 + n);
    _savedQueue = null;
    notifyListeners();
  }

  /// Moves a queue entry (indexes as in [queue]).
  void move(int from, int to) {
    if (from == to || from < 0 || from >= _order.length) return;
    final cur = index;
    final t = _order.removeAt(from);
    final q = _queued.removeAt(from);
    final at = to.clamp(0, _order.length);
    _order.insert(at, t);
    _queued.insert(at, q);
    _savedQueue = null;
    if (from == cur) {
      index = at;
    } else {
      var i = cur;
      if (from < i) i--;
      if (at <= i) i++;
      index = i;
    }
    _saveSession();
    notifyListeners();
  }

  /// Removes the rest of the album/playlist; songs added to the queue stay.
  void clearUpNext() {
    if (index < 0) return;
    final keep = index + 1 + queuedCount;
    _order = _order.sublist(0, keep);
    _queued = _queued.sublist(0, keep);
    // Forget the cleared songs, or turning shuffle off would bring them back.
    final left = {
      for (var k = 0; k < _order.length; k++)
        if (!_queued[k]) _order[k].id,
    };
    _original = _original.where((t) => left.contains(t.id)).toList();
    _savedQueue = null;
    notifyListeners();
  }

  Future<void> jumpTo(int i) => _playAt(i);

  Future<void> toggle() async {
    if (current == null) return;
    if (_needsOpen) {
      return _playAt(index);
    }
    // After the queue ended, play starts the last song again.
    if (!playing && _player.state.completed) return _playAt(index);
    await _player.playOrPause();
  }

  /// Plays / pauses (media keys, headphone buttons, notification).
  Future<void> play() async {
    if (current == null || playing) return;
    return toggle();
  }

  Future<void> pause() async {
    if (playing) await _player.pause();
  }

  bool _ducked = false;
  double _fade = 1;
  String _af = '';
  bool audioEffectsBypassed = false;

  /// A build of libmpv can reject a filter. Retry this track without effects
  /// instead of reporting a broken song or skipping it.
  Future<bool> _recoverAudioEffects(String error) async {
    if (!RegExp(
      r'audio filter.*fail|fail.*audio filter',
      caseSensitive: false,
    ).hasMatch(error)) {
      return false;
    }
    final native = _player.platform;
    if (_af.isEmpty ||
        audioEffectsBypassed ||
        native is! NativePlayer ||
        current == null) {
      return false;
    }
    audioEffectsBypassed = true;
    final gen = ++_generation;
    final at = _resumeAt ?? position;
    final wasPlaying = playing || _loading;
    await native.setProperty('af', '');
    if (gen == _generation && !_needsOpen) {
      _resumeAt = at;
      await _playAt(index, play: wasPlaying);
    }
    notifyListeners();
    return true;
  }

  int fadeSeconds = 0;
  double speed = 1;

  Future<void> _applyVolume() =>
      _player.setVolume(volume * (_ducked ? 0.3 : 1) * _fade);

  /// Playback speed (0.5 – 2). Pitch stays the same.
  Future<void> setSpeed(double v) async {
    speed = v;
    await _player.setRate(v);
    notifyListeners();
  }

  /// Equalizer and volume normalization, as an mpv audio filter chain.
  void setAudioEffects({required bool normalize, List<int>? eq}) {
    final af = audioFilterGraph(normalize: normalize, eq: eq);
    if (af == _af) return;
    _af = af;
    audioEffectsBypassed = false;
    final native = _player.platform;
    if (native is NativePlayer) native.setProperty('af', af).ignore();
  }

  /// Fades the volume at the start and end of a song.
  void _updateFade() {
    var f = 1.0;
    final t = current;
    if (fadeSeconds > 0 &&
        t != null &&
        !t.isRadio &&
        duration.inSeconds > fadeSeconds * 3 &&
        playing) {
      final s = fadeSeconds * 1000;
      final left = (duration - position).inMilliseconds;
      final at = position.inMilliseconds;
      if (left < s) {
        f = (left / s).clamp(0.0, 1.0);
      } else if (at < s) {
        f = (at / s).clamp(0.0, 1.0);
      }
    }
    if ((f - _fade).abs() > 0.03 || (f == 1 && _fade != 1)) {
      _fade = f;
      _applyVolume();
    }
  }

  /// Lowers the volume while another app speaks (navigation prompts).
  Future<void> setDucked(bool ducked) async {
    _ducked = ducked;
    await _applyVolume();
  }

  int _seekRevision = 0;
  int get seekRevision => _seekRevision;

  Future<void> seek(Duration d) async {
    if (_needsOpen) {
      // Not loaded yet (restored session): remember where to start.
      _resumeAt = d;
      _seekRevision++;
      position = d;
      _saveSession();
      notifyListeners();
      return;
    }
    final generation = _generation;
    await _player.seek(d);
    if (generation != _generation) return;
    _seekRevision++;
    position = duration > Duration.zero && d > duration ? duration : d;
    _saveSession();
    notifyListeners();
  }

  Future<void> setVolume(double v) async {
    volume = v.clamp(0, 100);
    await _applyVolume();
    notifyListeners();
  }

  @override
  Future<void> next() async {
    final i = _nextPlayable();
    if (i != null) await _playAt(i);
  }

  Future<void> previous() async {
    // A station has no start to go back to: previous is the station before.
    if (current?.isRadio ?? false) {
      if (index > 0) return _playAt(index - 1);
      if (repeat == LoopMode.all && _order.length > 1) {
        return _playAt(_order.length - 1);
      }
      return;
    }
    if (position > const Duration(seconds: 3) || index <= 0) {
      await _player.seek(Duration.zero);
    } else {
      for (var i = index - 1; i >= 0; i--) {
        if (canPlay(_order[i])) return _playAt(i);
      }
    }
  }

  void cycleRepeat() {
    repeat = LoopMode.values[(repeat.index + 1) % LoopMode.values.length];
    if (_needsOpen) _saveSession();
    notifyListeners();
  }

  /// Shuffles the songs after the current one (or restores their order).
  void toggleShuffle() {
    shuffle = !shuffle;
    final cur = current;
    if (cur != null) {
      // Songs added to the queue stay next, in their order; only the
      // album/playlist part is shuffled or put back in order.
      final curQueued = _queued[index];
      final queued = upNext.take(queuedCount).toList();
      List<Track> before = const [], after;
      if (shuffle) {
        after = [..._original]..remove(cur);
        after.shuffle(Random());
      } else {
        final i = curQueued ? -1 : _original.indexOf(cur);
        before = i < 0 ? const [] : _original.sublist(0, i);
        after = i < 0 ? [..._original] : _original.sublist(i + 1);
      }
      _order = [...before, cur, ...queued, ...after];
      _savedQueue = null;
      _queued = [
        for (final _ in before) false,
        curQueued,
        for (final _ in queued) true,
        for (final _ in after) false,
      ];
      index = before.length;
      _prefetch();
    }
    if (_needsOpen) _saveSession();
    notifyListeners();
  }

  // ---------- resume where you left off ----------

  /// Saves the queue and position (called on changes and every few seconds).
  void _saveSession() {
    if (sessionFile == null || current == null) return;
    _sessionSave ??= Timer(const Duration(milliseconds: 100), _writeSession);
  }

  File _positionFile(File queue) => File('${queue.path}.position');

  void _writeSession() {
    _sessionSave = null;
    final file = sessionFile;
    if (file == null || current == null) return;
    final queueChanged = _savedQueue == null;
    if (queueChanged) {
      _queueSnapshotId = DateTime.now().microsecondsSinceEpoch;
      _savedQueue = {
        'order': List<Track>.of(_order),
        'original': [for (final track in _original) track.id],
        'queued': [
          for (var i = 0; i < _queued.length; i++)
            if (_queued[i]) i,
        ],
      };
    }
    final checkpoint = {
      'queueId': _queueSnapshotId,
      'index': index,
      'positionMs': (_resumeAt ?? position).inMilliseconds,
      'from': playingFrom,
      'context': playingContext?.toJson(),
      'shuffle': shuffle,
      'repeat': repeat.index,
    };
    if (queueChanged) {
      _sessionWriter.saveLatestJson(file, {
        ..._savedQueue!,
        ...checkpoint,
      }, background: _order.length > 200);
    } else {
      _sessionWriter.saveLatestJson(_positionFile(file), checkpoint);
    }
  }

  /// Turns saving on/off; [file] null = off (and forgets the saved queue).
  void setSessionFile(File? file) {
    final previous = sessionFile;
    sessionFile = file;
    if (previous?.path != file?.path) _savedQueue = null;
    _updateSessionTimer();
    if (file == null) {
      _savedQueue = null;
      _sessionSave?.cancel();
      _sessionSave = null;
      if (previous != null) {
        _sessionWriter.remove(previous);
        _sessionWriter.remove(_positionFile(previous));
      }
      return;
    }
    _saveSession();
  }

  void _updateSessionTimer() {
    if (sessionFile != null && playing) {
      _sessionTimer ??= Timer.periodic(
        const Duration(seconds: 10),
        (_) => _saveSession(),
      );
    } else {
      _sessionTimer?.cancel();
      _sessionTimer = null;
    }
  }

  /// Loads the last session's queue, paused at the saved position.
  Future<void> restoreSession() async {
    final f = sessionFile;
    if (f == null || !await f.exists() || current != null) return;
    try {
      final j = await readJsonMap(f);
      final checkpoint = _positionFile(f);
      if (j['queueId'] != null && await checkpoint.exists()) {
        try {
          final position = await readJsonMap(checkpoint);
          if (position['queueId'] == j['queueId']) j.addAll(position);
        } on Exception {
          // The full queue snapshot also contains a valid checkpoint.
        }
      }
      if (sessionFile != f || current != null) return;
      final order = [
        for (final t in (j['order'] as List))
          user.resolveForDisplay(Track.fromJson((t as Map).cast())),
      ];
      final i = j['index'] as int? ?? 0;
      if (order.isEmpty || i < 0 || i >= order.length) return;
      final byId = {for (final t in order) t.id: t};
      _order = order;
      _savedQueue = null;
      _original = [
        for (final id in (j['original'] as List? ?? const [])) ?byId['$id'],
      ];
      final queued = {
        for (final k in (j['queued'] as List? ?? const [])) k as int,
      };
      _queued = [for (var k = 0; k < order.length; k++) queued.contains(k)];
      if (_original.isEmpty) {
        _original = [
          for (var k = 0; k < order.length; k++)
            if (!queued.contains(k)) order[k],
        ];
      }
      index = i;
      playingFrom = j['from'] as String?;
      if (j['context'] case final Map c) {
        playingContext = PlayContext.fromJson(c.cast());
      }
      shuffle = j['shuffle'] as bool? ?? false;
      repeat =
          LoopMode.values[(j['repeat'] as int? ?? 0).clamp(
            0,
            LoopMode.values.length - 1,
          )];
      _resumeAt = Duration(milliseconds: j['positionMs'] as int? ?? 0);
      position = _resumeAt!;
      duration = order[i].duration ?? Duration.zero;
      _needsOpen = true;
      notifyListeners();
    } catch (_) {}
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    // Cheap: only writes when the song or queue shape changed.
    final key =
        '$index/${_order.length}/${current?.id}/$playing/$shuffle/$repeat';
    if (key != _lastSavedKey && current != null && !_needsOpen) {
      _lastSavedKey = key;
      _saveSession();
    }
  }

  String? _lastSavedKey;

  @override
  void dispose() {
    _sleepTimer?.cancel();
    _sessionTimer?.cancel();
    _sessionSave?.cancel();
    _liveTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _position.dispose();
    _player.dispose();
    super.dispose();
  }
}
