import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:path/path.dart' as p;

import 'explicit_first.dart';
import 'flac_first.dart';
import 'next_preload.dart';
import 'recording_length.dart';
import '../core/play_context.dart';
import '../core/play_queue.dart';
import '../core/request_cancellation.dart';
import '../core/remix.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import 'device_sync.dart';
import 'loudness.dart';
import 'non_music_skips.dart';
import 'waveform.dart';
import 'april_first.dart';
import 'jam.dart';
import 'podcast_library.dart';
import 'snapshot_writer.dart';
import '../sources/direct_streams.dart';
import '../sources/resolver.dart';
import 'user_library.dart' show UserLibrary;

enum LoopMode { off, all, one }

/// The equalizer and volume levelling as an mpv filter chain.
///
/// The first step gives the filters one format and rate, which keeps the five
/// EQ bands valid for low sample rate files (the top one is above Nyquist for
/// some radio). It is mpv's own filter, as are only a few of FFmpeg's in the
/// libraries media_kit ships; see tool/audio_libs.py.
String audioFilterGraph({List<int>? eq, RemixFx? fx, List<String> before = const []}) {
  final bands = const [60, 230, 910, 3600, 14000];
  final own = [
    if (eq != null && eq.length == bands.length)
      for (var i = 0; i < 5; i++)
        if (eq[i] != 0)
          'equalizer=f=${bands[i]}:t=o:w=1.5:g=${eq[i].clamp(-12, 12)}',
  ];
  final parts = [...before, ...fx == null ? own : fx.filters(own)];
  return parts.isEmpty
      ? ''
      : 'format=format=floatp:srate=48000,lavfi=[${parts.join(',')}]';
}

/// Playback and the play queue.
///
/// The queue lives here; media_kit only ever holds the song that is playing.
/// Online songs are resolved to a stream link when they are about to play
/// (and the next one is fetched in the background), so starting an album
/// never waits for every song's link, and tapping another song stops the old
/// one straight away.
class PlayerService extends ChangeNotifier implements JamPlayer, SyncPlayer {
  PlayerService(
    this.user,
    this.resolver, {
    Player? player,
    Duration resolveTimeout = const Duration(seconds: 25),
  }) : _resolveTimeout = resolveTimeout,
       _player =
           player ??
           Player(configuration: const PlayerConfiguration(title: 'Arion')) {
    _subs.addAll([
      _player.stream.playing.listen((v) {
        if ((_needsOpen && v) || playing == v) return;
        playing = v;
        _updateSessionTimer();
        notifyListeners();
      }),
      _player.stream.position.listen((v) {
        if (_needsOpen || (_loading && !_openingMedia)) return;
        position = fromSourcePosition(v);
        // Heard for real: only now it counts as a song that plays.
        if (!_moved && !_loading && playing && v > (_startedAt ?? v)) {
          _moved = true;
          _failuresInARow = 0;
        }
        if (!_loading) _startedAt ??= v;
        _skipNonMusic(v);
        _skipSilence(v);
        if (podcasts case final library?) {
          final playing = current;
          // Not while the next one loads: the position is still the old one's.
          if (playing != null && playing.isPodcast && !_loading) library.report(playing, v, duration);
        }
        if (fadeSeconds > 0 || _fade != 1 || _fx != null) _updateFade();
        if (position > const Duration(seconds: 10) && playing && !sleepAfterSong && _ahead?.$1 != current?.id && _canCarryOn) _lookAhead(current!);
      }),
      _player.stream.duration.listen((v) {
        if (_needsOpen) return;
        _rawDuration = v;
        // The old song closing: the new one's length is shown already.
        if (_loading && v == Duration.zero) return;
        final length = _fx?.lengthOf(v) ?? v;
        if (duration == length) return;
        duration = length;
        final t = current;
        if (t != null && !previewing && !_loading && t.duration == null && t.remix == null && v >= const Duration(seconds: 1)) {
          onDurationKnown?.call(t, v);
        }
        notifyListeners();
      }),
      _player.stream.buffering.listen((v) {
        final next = !_needsOpen && (v || _loading);
        if (buffering == next) return;
        buffering = next;
        notifyListeners();
      }),
      _player.stream.completed.listen((done) {
        if (!done || _loading || _needsOpen) return;
        if (_cutOff) return unawaited(_reconnect());
        // An episode played to its end is finished, however short it is.
        if (current case final episode? when episode.isPodcast) podcasts?.setPlayed(episode, true);
        if (_appended == null) return _onCompleted();
        // The next song is already queued in the engine, which reports the
        // end of this one just before it moves on. Step in only if it doesn't.
        final generation = _generation;
        _handover?.cancel();
        _handover = Timer(const Duration(milliseconds: 700), () {
          if (generation != _generation || _appended == null) return;
          _appended = null;
          _wantedNext = null;
          _onCompleted();
        });
      }),
      _player.stream.playlist.listen((list) {
        if (list.index == 1) _onAdvanced();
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
  static bool _isNetworkHiccup(String e) => _networkHiccup.hasMatch(e);
  static final _networkHiccup = RegExp(
    r'ffurl_read|tcp:|tls:|connection reset|timed out|timeout|reconnect|end of file|broken pipe',
    caseSensitive: false,
  );
  static final _audioFilterFailure = RegExp(
    r'audio filter.*fail|fail.*audio filter',
    caseSensitive: false,
  );

  static final _openingFailure = RegExp(
    r'failed to open|error opening|unable to open|http error|audio filter.*fail|failed to recognize|server returned|invalid data|error while decoding|no audio streams',
    caseSensitive: false,
  );
  static final _unreadableAudio = RegExp(
    r'failed to open|error opening|unable to open|failed to recognize|invalid data|error while decoding|no audio streams',
    caseSensitive: false,
  );

  /// Supplies a durable album cover for system media controls.
  String? Function(Track)? cachedArtwork;

  /// Saves the cover at a web address, for [cachedArtwork] to find.
  Future<void> Function(String url)? fetchArtwork;
  int coverVersion = 0;
  void refreshArtwork() {
    coverVersion++;
    notifyListeners();
  }

  /// Used to play downloaded copies instead of streaming.
  final UserLibrary user;
  final StreamResolver resolver;
  final Player _player;
  final Duration _resolveTimeout;
  final List<StreamSubscription> _subs = [];

  /// Which songs play in what order; see [PlayQueue] for the rules.
  final _queue = PlayQueue();
  List<Track> get _order => _queue.order;
  List<Track> get _original => _queue.original;
  List<bool> get _queued => _queue.queued;
  @override
  int get index => _queue.index;
  set index(int value) => _queue.index = value;
  @override
  bool playing = false;
  bool buffering = false;
  bool shuffle = false;

  /// Your shuffle setting. [shuffle] is what the current queue does: playing
  /// something in order (an album, a podcast) leaves the setting alone.
  bool _shuffleWanted = false;
  LoopMode repeat = LoopMode.off;
  final _position = ValueNotifier(Duration.zero);
  ValueListenable<Duration> get positionListenable => _position;
  @override
  Duration get position => _position.value;
  set position(Duration value) => _position.value = value;
  Duration duration = Duration.zero;
  double volume = 100;

  /// Told when the volume was changed, to keep it for the next start.
  void Function(double volume)? onVolume;
  String? lastError;

  /// For radio: what the station says is playing right now (the stream's
  /// "Artist - Title"), or null when it doesn't say.
  @override
  String? liveTitle;
  Timer? _liveTimer;

  /// Called when a radio station starts (Radio Browser counts plays).
  void Function(Track station)? onStationStarted;

  static String get _unavailableOffline => tr('This song isn’t available offline.');
  bool _offlineMode = false;
  bool get offlineMode => _offlineMode;
  /// Uses the library's cached file check, so walking the queue (repeat
  /// all, offline) doesn't stat every file on the UI thread. Opening a song
  /// still checks its file for real ([_media]).
  bool canPlay(Track track) =>
      !user.blocks(track) && (_offlineMode ? user.playableFileForDisplay(track) != null : track.isPlayable);

  /// Told when you pick a song of an artist you chose not to hear.
  void Function()? onBlocked;

  /// After an artist was blocked or allowed again: their song stops, and what
  /// comes next is chosen again.
  Future<void> blocksChanged() async {
    final song = current;
    // Paused, it stays put: [toggle] goes past it.
    if (song == null || !playingOrStarting || !user.blocks(song)) return notifyListeners();
    if (_nextPlayable() != null) return _advance();
    await pause();
  }

  void setOfflineMode(bool value) {
    if (_offlineMode == value) return;
    _offlineMode = value;
    if (value) _setSmart(false);
    if (value) _cancelStreamRequests();
    if (!value && lastError == _unavailableOffline) lastError = null;
    final track = current;
    if (value && track != null && !_needsOpen && (_loading || !_playingFile)) {
      final wasPlaying = playingOrStarting;
      ++_generation;
      _loading = false;
      buffering = false;
      _resumeAt = position;
      _needsOpen = true;
      unawaited(_stopPlayer());
      if (user.playableFile(track) == null) {
        lastError = _unavailableOffline;
      } else if (wasPlaying) {
        unawaited(_playAt(index, resumeAt: _resumeAt));
      }
    }
    notifyListeners();
  }

  /// Replace a track in the current queue after its tags have been edited.
  void refreshTrack(Track track) {
    if (!_queue.replaceTrack(track)) return;
    _savedQueue = null;
    _saveSession();
    notifyListeners();
  }

  bool _playingFile = false;
  String? _playingFilePath;

  /// Skip to the next song when one can't be played (Settings → Player & playback).
  bool autoSkip = true;

  /// Where the queue is saved so the next launch can pick up where you left
  /// off (Settings → Player & playback → Resume where you left off). Null = off.
  File? sessionFile;
  Timer? _sessionTimer;
  Timer? _sessionSave;
  int? _queueSnapshotId;
  final _sessionWriter = SnapshotWriter();
  Map<String, dynamic>? _savedQueue;

  /// Restored from the last session but not loaded into the player yet:
  /// pressing play opens it at [_resumeAt].
  bool _needsOpen = false;
  Duration? _resumeAt;

  /// What the queue was started from ("Liked Songs", an album, …), shown as
  /// "Playing from" on the Now Playing screen like Spotify.
  String? playingFrom;

  /// The album / playlist the queue was started from, for Recently played.
  PlayContext? playingContext;

  /// Whether the queue is from [context] and can simply go on.
  ///
  /// A list that isn't remembered as one, such as an artist's songs, goes by
  /// its [queueOwner] (see [PlayOwned]).
  bool isOn(Object? context) =>
      context != null &&
      current != null &&
      !previewing &&
      !jamOn &&
      !(followingJam?.call() ?? false) &&
      (context is PlayContext ? playingContext?.key == context.key : queueOwner == context) &&
      !(_ended && !playing && _nextPlayable() == null);

  /// Bumped on every song change so a slow link lookup can't start a song
  /// the user has already skipped past.
  int _generation = 0;

  /// Goes up each time a song starts over or gives way to another, so that
  /// another device can tell this playing of it from the next.
  int _turn = 0;
  int get turn => _turn;
  bool _loading = false;
  bool _retried = false;
  bool _openingMedia = false;
  String? _openingError;
  String? _playingFormat;
  RequestCancellation? _activeResolution;
  /// The next song's link being looked up ahead of time: its id, a way to
  /// stop it, and when it's done (never fails).
  (String, RequestCancellation, Future<void>)? _backgroundResolution;

  /// Stops lookups in progress, except the background one for [keep]: when
  /// the user skips to the song being prefetched, that work is reused.
  void _cancelStreamRequests({String? keep}) {
    _activeResolution?.cancel();
    if (keep != null && _backgroundResolution?.$1 == keep) return;
    _backgroundResolution?.$2.cancel();
    _backgroundResolution = null;
  }

  // Gapless playback: the next song is handed to the engine while this one
  // still plays, and it moves on by itself without a pause.
  bool _gapless = false;
  set gapless(bool value) {
    if (_gapless == value) return;
    _gapless = value;
    _syncNext();
  }

  /// The song queued in the engine behind the current one: id, media, format.
  (String, Media, String?)? _appended;
  String? _wantedNext;
  Future<void> _appending = Future.value();
  Timer? _handover;

  /// The song ran to its end and nothing else was loaded. Queueing one now
  /// would make the engine carry on by itself.
  bool _ended = false;
  Map<String, String>? _openHeaders;

  Future<void> _stopPlayer() {
    _ended = false;
    _endedEarly = false;
    _appended = null;
    _wantedNext = null;
    _handover?.cancel();
    return _player.stop();
  }

  /// What should follow without a pause; null when the usual way is needed.
  Track? get _gaplessNext {
    final song = current;
    if (!_gapless || song == null || _loading || _needsOpen || _ended) return null;
    if (previewing || sleepAfterSong || repeat == LoopMode.one || song.isRadio || song.isPodcast) return null;
    final i = _nextPlayable();
    if (i == null) return null;
    final next = _order[i];
    // A remix needs its effects set before it starts.
    return next.isRadio || next.isPodcast || song.remix != null || next.remix != null || _unsizedWholeFile(next) ? null : next;
  }

  /// Whether getting [t] ready ahead could mean fetching a whole file of
  /// unknown size: HiFi songs come in pieces, joined before anything plays,
  /// and no limit reaches that.
  bool _unsizedWholeFile(Track t) =>
      t.duration == null &&
      user.playableFile(t) == null &&
      (_source(t).origin == TrackOrigin.hifi || (flac?.wants(t) ?? false) || (explicit?.wants(t) ?? false));

  /// How long a downloaded file is, to tell a remix's recording from another.
  Future<Duration?> Function(String path) fileLength = audioFileLength;

  NextPreload? _preload;
  set preload(NextPreload value) {
    _preload = value..onReady = _useFile;
    _syncPreload();
  }

  /// What the songs loaded ahead take up.
  Future<int> loadedAheadSize() async => await _preload?.size() ?? 0;

  /// Deletes them, but not what is playing or about to.
  void clearLoadedAhead() =>
      _preload?.clear(inUse: {?current?.id, ?_appended?.$1, ?_wantedNext});

  /// The longest song fetched ahead: hour-long mixes aren't worth the data.
  static const _preloadLimit = Duration(minutes: 20);

  /// How many songs are fetched ahead: your setting, more for the host of a
  /// Jam.
  int Function()? preloadCount;

  /// [preloadCount] gives another number now.
  void preloadCountChanged() => _syncPreload();

  /// Those of the next songs that have to come from the network.
  List<({String id, Track track})> get _preloadNext {
    final song = current;
    if (song == null || _needsOpen || _ended || _offlineMode) return const [];
    if (previewing || sleepAfterSong || repeat == LoopMode.one) return const [];
    final coming = <String, Track>{};
    final count = preloadCount?.call() ?? 1;
    final limit = repeat == LoopMode.all ? _order.length - 1 : _order.length - index - 1;
    for (var step = 1; step <= limit && coming.length < count; step++) {
      final next = _order[(index + step) % _order.length];
      if (next.id != song.id && canPlay(next)) coming[next.id] = next;
    }
    return [
      for (final next in coming.values)
        if (_worthPreloading(next)) (id: next.id, track: _source(next)),
    ];
  }

  bool _worthPreloading(Track next) {
    if (next.isRadio || next.isPodcast || next.remix != null || next.openedFile != null || user.playableFile(next) != null) return false;
    // yt-dlp can't be told to stop at a size, and what has no length may be a
    // stream without an end.
    if (next.duration == null && StreamResolver.usesYtDlp(_source(next))) return false;
    if (_unsizedWholeFile(next)) return false;
    return (next.duration ?? Duration.zero) <= _preloadLimit;
  }

  void _syncPreload() {
    final preload = _preload;
    // While a song loads the queue is between two states: wait for it.
    if (preload == null || _loading) return;
    // The engine may hold the next song's file, or be about to.
    preload.wantAll(_preloadNext, current: current?.id, inUse: {?_appended?.$1, ?_wantedNext});
  }

  /// The engine may hold the next song's link already: give it the file
  /// instead, unless the current song is about to end.
  void _useFile(String id) {
    _appending = _appending.then((_) async {
      if (_appended?.$1 != id || duration - position < const Duration(seconds: 10)) return;
      _appended = null;
      await _player.remove(1);
      _wantedNext = null;
      _syncNext();
    }).catchError((Object error) {
      debugPrint('Could not queue the preloaded song: ${error.runtimeType}');
    });
  }

  /// Keeps the engine's queued song in step with ours.
  void _syncNext() {
    final id = _gaplessNext?.id;
    if (id == _wantedNext) return;
    _wantedNext = id;
    _appending = _appending.then((_) => _updateNext()).catchError((Object error) {
      debugPrint('Could not queue the next song: ${error.runtimeType}');
    });
  }

  Future<void> _updateNext() async {
    final generation = _generation;
    final track = _gaplessNext;
    if (track?.id == _appended?.$1) return;
    if (_appended != null) {
      _appended = null;
      await _player.remove(1);
    }
    if (track == null || generation != _generation) return;
    if (_backgroundResolution case (final id, _, final done) when id == track.id) await done;
    final cancellation = RequestCancellation();
    final (Media, String?) resolved;
    try {
      resolved = await _media(track, cancellation: cancellation);
    } finally {
      cancellation.cancel();
    }
    if (generation != _generation || _gaplessNext?.id != track.id) return;
    var (media, formatId) = resolved;
    // A moment for its parts to skip, so a talking intro isn't played.
    await nonMusic?.segments(track).timeout(const Duration(seconds: 3), onTimeout: () => const []);
    await _readSilenceAhead(track).timeout(const Duration(seconds: 3), onTimeout: () {});
    if (_introEnd(track) case final intro?) media = media.copyWith(start: intro);
    // Reading ahead reuses this song's request headers, so only when the
    // next one wants the same.
    final native = _player.platform;
    if (native is NativePlayer) {
      await native.setProperty('prefetch-playlist', mapEquals(_openHeaders, media.httpHeaders) ? 'yes' : 'no');
    }
    // The engine's answer took time: the song may have changed meanwhile.
    if (generation != _generation || _gaplessNext?.id != track.id) return;
    _appended = (track.id, media, formatId);
    await _player.add(media);
    if (_normalize && _worthMeasuring(track, media)) loudness?.measure(track.id, media, wanted: () => _levelWanted(track.id, media)).ignore();
  }

  /// The engine moved on to the queued song: catch our state up with it.
  void _onAdvanced() {
    final appended = _appended;
    if (appended == null || _loading || _needsOpen) return;
    _handover?.cancel();
    _appended = null;
    _wantedNext = null;
    final i = _nextPlayable();
    // The queue changed in the same instant: do it the usual way.
    if (sleepAfterSong || i == null) {
      sleepAfterSong = false;
      unawaited(_rest());
      return;
    }
    if (_order[i].id != appended.$1 || repeat == LoopMode.one) {
      unawaited(_playAt(repeat == LoopMode.one ? index : i));
      return;
    }
    ++_generation;
    _turn++;
    final track = _order[_goTo(i)];
    // The song before's parts to skip are not this one's.
    unawaited(_loadSkips(track, _generation));
    _openHeaders = appended.$2.httpHeaders;
    _playingFormat = appended.$3;
    _playingFilePath = user.playableFile(track);
    _keepFileOf(appended.$2);
    _playingFile = _playingFilePath != null;
    unawaited(_loadSilence(track, _generation));
    _stopFallbacks();
    _retried = false;
    _failuresInARow = 0;
    _resumeAt = null;
    _openedAt = _startedAt = null;
    _moved = false;
    lastError = null;
    liveTitle = null;
    position = Duration.zero;
    duration = _player.state.duration > Duration.zero ? _player.state.duration : (track.duration ?? Duration.zero);
    _levelSong(track, appended.$2).ignore();
    // Drop the finished song so the current one is first again.
    _appending = _appending.then((_) => _player.remove(0)).catchError((Object _) {});
    _recordRecent(track);
    notifyListeners();
    _prefetch();
  }

  /// The first of April's song, set up at start-up.
  AprilFirst? aprilFirst;
  Track? _prank;

  /// Where the song behind [_prank] was to pick up.
  (Track, Duration)? _afterPrank;

  /// Whether [t] is the song put in front of yours, which counts for nothing.
  bool isPrank(Track t) => identical(t, _prank);

  /// The song to put in front of [next], when today is the day for it.
  Track? _prankFor(Track next) {
    final april = aprilFirst;
    if (april == null || !april.due || previewing || _takingOver || jamOn || (followingJam?.call() ?? false)) return null;
    if (next.isRadio || next.isPodcast || next.fromJamHost) return null;
    // A copy you downloaded goes first, and is what plays offline. (A copy of
    // the entry: told apart from your own by being another object.)
    final song = user.downloadedTracksForDisplay.where(AprilFirst.isIt).firstOrNull?.copyWith() ?? april.song();
    // Playing it yourself is no surprise, and a blocked artist stays unheard.
    if (AprilFirst.isIt(next) || !canPlay(song)) return null;
    return _prank = song;
  }

  void _recordRecent(Track t) {
    // It started: that was this year's.
    if (isPrank(t)) return aprilFirst?.done();
    if (previewing || t.fromJamHost) return;
    final ctx = playingContext;
    if (t.isRadio) {
      user.addRecentStation(t);
    } else if (ctx != null && !(index < _queued.length && _queued[index])) {
      user.addRecentContext(ctx, _original);
    } else {
      user.addRecent(t);
    }
  }

  /// Looks for the same recording elsewhere when a song won't play.
  Stream<Track> Function(Track song)? findReplacements;
  Stream<Track> Function(Track station)? findRadioAlternatives;

  /// The last resort for a song no source can play: a copy another of your
  /// devices has, to play from a file.
  Future<Track?> Function(Track song, bool Function() cancelled)? borrowFromPaired;

  /// The playback attempt a borrowed copy is being fetched for.
  int _borrowFor = -1;
  void Function(Track song)? onUnreadableDownload;

  /// Songs playing from another source this session, by their own id. The
  /// song itself isn't changed, so likes and playlists stay as they are.
  final _replacements = <String, Track>{};

  /// Plays the FLAC of a song instead, when that is wanted and there.
  FlacFirst? flac;

  /// The songs in [_replacements] that are there for their FLAC.
  final _flacIds = <String>{};

  ExplicitFirst? explicit;

  /// The songs in [_replacements] that are there for being explicit.
  final _explicitIds = <String>{};
  (String, StreamIterator<Track>)? _fallbacks;
  Track _source(Track t) => _replacements[t.id] ?? t;

  /// A download that was passed over isn't what is playing.
  void _keepFileOf(Media media) {
    final path = _playingFilePath;
    if (path == null || media.uri == Media(path).uri) return;
    _playingFilePath = null;
    _playingFile = false;
  }

  void _stopFallbacks() {
    final active = _fallbacks;
    _fallbacks = null;
    _borrowFor = -1;
    if (active != null) unawaited(active.$2.cancel());
  }

  /// Where the current song is really coming from, if not its own source.
  TrackOrigin? get replacementOrigin {
    final song = current, copy = _replacements[song?.id];
    return song == null || song.isRadio || copy?.id == song.id ? null : copy?.origin;
  }

  /// Resolved links, kept for a while (Musify's expire after about an hour).
  final _links = <String, (Media, String?, DateTime)>{};
  static const _linkTtl = Duration(minutes: 20);

  @override
  List<Track> get queue => List.unmodifiable(_order);
  @override
  int get queueLength => _order.length;
  @override
  Track? get current => _queue.current;

  /// [PlayQueue.goTo]; a song that left the queue must leave the saved one too.
  int _goTo(int i, {bool keep = false}) {
    final before = _order.length;
    final at = _queue.goTo(i, keep: keep);
    if (_order.length != before) _savedQueue = null;
    return at;
  }

  int? _nextPlayable() =>
      _queue.nextPlayable(canPlay, wrap: repeat == LoopMode.all);

  /// Songs after the current one.
  Track trackAt(int queueIndex) => _queue.trackAt(queueIndex);

  int get upNextCount => _queue.upNextCount;

  Track? get firstUpNext => _queue.firstUpNext;

  @override
  List<Track> get upNext => _queue.upNext;

  /// Whether what is playing was added with "Add to queue", and so isn't from
  /// what [playingFrom] names.
  bool get playingQueued => current != null && _queue.isQueued(index) && !isPrank(current!);

  /// How many of [upNext] (from the start) were added with "Add to queue".
  int get queuedCount => _queue.queuedCount;

  /// Where podcast episodes are remembered; set once at startup.
  PodcastLibrary? podcasts;

  Future<(Media, String?)> _media(
    Track t, {
    required RequestCancellation cancellation,
    bool fresh = false,
    String? excludeFormat,
    bool plain = false,
  }) async {
    if (t.remix != null) {
      // Another copy of the original, where its own wouldn't play, keeps the
      // effects: they belong to the remix.
      return _media(_replacements[t.id] ?? user.sourceOf(t), cancellation: cancellation, fresh: fresh, excludeFormat: excludeFormat, plain: true);
    }
    var file = user.playableFile(t);
    // A remix's cuts don't fit a download of another length. Without a network
    // it is still better than nothing.
    if (file != null && plain && !t.isLocal && !_offlineMode && !await fileFits(file, t.duration, fileLength)) file = null;
    if (file != null) return (Media(file), null);
    if (t.openedFile != null) {
      throw const FileSystemException('The opened file is missing.');
    }
    if (_offlineMode) throw FileSystemException(_unavailableOffline);
    // Queue snapshots can still carry the path of a deleted download.
    if (!t.isLocal && t.path != null) {
      final original = user.stored(t.id);
      if (original == null || original.path != null || !original.isPlayable) {
        throw const FileSystemException('The downloaded file is missing.');
      }
      t = original;
    }
    // Fetched ahead of time. A retry goes back to the network. Not for a
    // remix: the file may be the version you prefer, not its recording.
    if (!plain && !fresh && excludeFormat == null) {
      if (_preload?.fileFor(t.id) case final ready?) return (Media(ready), null);
    }
    if (_flacIds.contains(t.id) && !(flac?.wants(t) ?? false)) {
      _flacIds.remove(t.id);
      _replacements.remove(t.id);
    }
    // Switched off since: the song's own version again.
    if (_explicitIds.contains(t.id) && !(explicit?.wants(t) ?? false)) {
      _explicitIds.remove(t.id);
      _flacIds.remove(t.id);
      _replacements.remove(t.id);
    }
    // Not for a remix: another version wouldn't fit its cuts.
    if (!plain && !_replacements.containsKey(t.id)) {
      final uncensored = await explicit?.find(t, cancellation);
      if (cancellation.isCancelled) throw const _CancelledPlaybackLookup();
      if (uncensored != null) {
        _replacements[t.id] = uncensored;
        _explicitIds.add(t.id);
        _links.remove(uncensored.id);
      }
      // Its FLAC, then, is the explicit one's.
      final found = await flac?.find(uncensored ?? t, cancellation);
      if (cancellation.isCancelled) throw const _CancelledPlaybackLookup();
      if (found != null) {
        _replacements[t.id] = found.track;
        _flacIds.add(t.id);
        final media = Media(found.stream.url, httpHeaders: found.stream.headers);
        _links.remove(found.track.id);
        if (_links.length >= 64) _links.remove(_links.keys.first);
        _links[found.track.id] = (media, null, DateTime.now().add(_linkTtl));
        return (media, null);
      }
    }
    // Likewise what was found for the song itself. A remix's own stand-in was
    // already taken, above.
    if (!plain) t = _source(t);
    final cached = _links[t.id];
    if (!fresh && cached != null && DateTime.now().isBefore(cached.$3)) {
      return (cached.$1, cached.$2);
    }
    final r = await Future.any([
      cancellation
          .run(() => resolver.resolve(t, excludeFormat: excludeFormat))
          .timeout(_resolveTimeout),
      cancellation.signal.then<ResolvedStream>(
        (_) => throw const _CancelledPlaybackLookup(),
      ),
    ]);
    if (cancellation.isCancelled) throw const _CancelledPlaybackLookup();
    final media = Media(r.url, httpHeaders: r.headers);
    if (resolver.needsResolve(t)) {
      final now = DateTime.now();
      var expires = now.add(_linkTtl);
      final uri = Uri.tryParse(r.url);
      if (uri?.host.endsWith('.googlevideo.com') ?? false) {
        final seconds = int.tryParse(uri!.queryParameters['expire'] ?? '');
        if (seconds != null && seconds > 0 && seconds < 8640000000000) {
          final signedExpiry = DateTime.fromMillisecondsSinceEpoch(
            seconds * 1000,
          ).subtract(const Duration(minutes: 1));
          if (signedExpiry.isBefore(expires)) expires = signedExpiry;
        }
      }
      _links.remove(t.id);
      if (_links.length >= 64) _links.remove(_links.keys.first);
      _links[t.id] = (media, r.formatId, expires);
    }
    return (media, r.formatId);
  }

  /// Starts the song at [i]. Reopening the current item can pass its position.
  Future<void> _playAt(
    int i, {
    bool fresh = false,
    bool play = true,
    String? excludeFormat,
    Duration? resumeAt,
  }) async {
    if (i < 0 || i >= _order.length) return;
    // (A retry of the song already on isn't a new pick.)
    if (!fresh && user.blocks(_order[i])) return onBlocked?.call();
    if (!fresh && !canPlay(_order[i])) {
      lastError = _unavailableOffline;
      notifyListeners();
      return;
    }
    _resumeAt = resumeAt;
    // Where the song before was opened is not this one's place.
    _openedAt = _startedAt = null;
    _moved = false;
    _needsOpen = false;
    _openingMedia = false;
    _openingError = null;
    _playingFormat = null;
    _playingFile = false;
    _playingFilePath = null;
    if (!fresh) {
      _retried = false;
      _stopFallbacks();
    }
    final gen = ++_generation;
    if (!fresh) _turn++;
    _playWhenLoaded = play;
    _cancelStreamRequests(keep: fresh ? null : _order[i].id);
    // A song that failed hasn't had its turn yet.
    i = _goTo(i, keep: lastError != null);
    // Past the last suggestion, more are looked for.
    if (smartShuffle && _queue.suggestionsAhead == 0 && _queue.upNextCount - _queue.queuedCount >= 1) unawaited(_suggest());
    if (_afterPrank case (final song, final at) when identical(_order[i], song)) {
      _resumeAt ??= at;
      _afterPrank = null;
    }
    lastError = null;
    liveTitle = null;
    unawaited(_loadSkips(_order[i], gen));
    _quiet = null;
    // The same song again where it was: no jump to its start meanwhile.
    position = fresh ? resumeAt ?? Duration.zero : Duration.zero;
    duration = _order[i].duration ?? Duration.zero;
    _loading = true;
    buffering = true;
    notifyListeners();
    // Silence the old song now instead of when the new link is ready.
    var t = _order[i];
    try {
      await _stopPlayer();
      if (gen != _generation) return;
      _playingFilePath = user.playableFile(t);
      _playingFile = _playingFilePath != null;
      if (_backgroundResolution case (final id, _, final done) when id == t.id && !fresh) {
        await done; // its link is then waiting in _links
        if (gen != _generation) return;
      }
      final cancellation = _activeResolution = RequestCancellation();
      final (Media, String?) resolved;
      try {
        resolved = await _media(
          t,
          cancellation: cancellation,
          fresh: fresh,
          excludeFormat: excludeFormat,
        );
      } finally {
        cancellation.cancel();
        if (identical(_activeResolution, cancellation)) {
          _activeResolution = null;
        }
      }
      final (media, formatId) = resolved;
      if (gen != _generation) return;
      _keepFileOf(media);
      // Not waited for: a long file takes a while to read.
      unawaited(_loadSilence(t, gen));
      _playingFormat = formatId;
      _openHeaders = media.httpHeaders;
      _openingMedia = true;
      // Its effects may have been changed while its link was looked up.
      if (previewing && current?.id == t.id) t = current!;
      await _applyEffects(t);
      if (gen != _generation) return;
      await _levelSong(t, media);
      if (gen != _generation) return;
      // Podcast episodes pick up where you stopped. The engine is told where
      // to start as it opens: a seek sent before a stream has loaded can be
      // dropped, and the episode then began again and lost your place.
      var resume = _resumeAt ?? (t.isPodcast ? podcasts?.positionOf(t) : _introEnd(t));
      _pressedWhileOpening = false;
      final fx = _fx;
      var opened = resume != null && resume > Duration.zero ? media.copyWith(start: _toSource(resume)) : media;
      if (fx != null) {
        opened = opened.copyWith(start: _toSource(resume ?? Duration.zero), end: fx.trimEnd);
      }
      await _player.open(opened, play: _playWhenLoaded);
      if (gen != _generation) return;
      if (_openingError case final error?) throw StateError(error);
      if (resume != null && resume > Duration.zero) await _player.seek(_toSource(resume));
      if (gen != _generation) return;
      // Sought while it opened: the last place asked for is the one.
      // Again after a press is carried out: a seek can arrive during that too.
      do {
        while (_resumeAt != null && _resumeAt != resume) {
          resume = _resumeAt;
          await _player.seek(_toSource(resume!));
          if (gen != _generation) return;
        }
        if (_openingError case final error?) throw StateError(error);
        if (_pressedWhileOpening) {
          _pressedWhileOpening = false;
          await (_playWhenLoaded ? _player.play() : _player.pause());
          if (gen != _generation) return;
        }
      } while (_pressedWhileOpening || (_resumeAt != null && _resumeAt != resume));
      _resumeAt = null;
      _openingMedia = false;
      _loading = false;
      _startedAt = null;
      _moved = false;
      _openedAt = resume;
      buffering = _player.state.buffering;
      _recordRecent(t);
      if (t.isRadio) {
        onStationStarted?.call(t);
        _watchLiveTitle(gen);
      }
      _prefetch();
    } catch (e) {
      if (gen != _generation) return;
      if (await _recoverAudioEffects('$e') || gen != _generation) return;
      if (_canRetryStream(t)) {
        await _retryStream(t, at: _resumeAt ?? position, play: _playWhenLoaded);
        return;
      }
      await _failPlayback(t, error: '$e', play: _playWhenLoaded);
      return;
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
      } catch (_) {
        // No station title right now (asked every 5 s).
      }
      final title = v.isEmpty || v == '-' ? null : v;
      if (title != liveTitle && gen == _generation) {
        liveTitle = title;
        notifyListeners();
      }
    }

    read();
    _liveTimer = Timer.periodic(const Duration(seconds: 5), (_) => read());
  }

  Future<void> _readSilenceAhead(Track t) async {
    if (!_maySkipSilence(t)) return;
    if (user.playableFile(t) case final file?) await _silence!.readSilence(t.id, file);
  }

  /// Fetch the next song's link in the background so it starts instantly.
  void _prefetch() {
    // The next song's parts to skip, ready before it starts.
    if (_nextPlayable() case final i? when !_offlineMode) nonMusic?.segments(_order[i]).ignore();
    final n = index + 1;
    final track = n < _order.length ? _order[n] : null;
    if (_nextPlayable() case final i?) unawaited(_readSilenceAhead(_order[i]));
    if (track != null && track.id == _backgroundResolution?.$1) return;
    _backgroundResolution?.$2.cancel();
    _backgroundResolution = null;
    if (_offlineMode || track == null || _unsizedWholeFile(track) || !(resolver.needsResolve(_source(track)) || (flac?.wants(track) ?? false) || (explicit?.wants(track) ?? false))) return;
    final cancellation = RequestCancellation();
    final done = _media(track, cancellation: cancellation).then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      cancellation.cancel();
      if (identical(_backgroundResolution?.$2, cancellation)) {
        _backgroundResolution = null;
      }
    });
    _backgroundResolution = (track.id, cancellation, done);
  }

  // Sleep timer: stops after a set time, or when the current song ends.
  Timer? _sleepTimer;
  DateTime? sleepAt;
  bool sleepAfterSong = false;
  bool get sleepActive => sleepAt != null || sleepAfterSong;

  /// Whether you want the song playing. While one loads, pausing has nothing to
  /// pause yet, but the song mustn't start after it.
  bool _playWhenLoaded = true;

  /// Play or pause was pressed after the engine was told which of them.
  bool _pressedWhileOpening = false;

  void _setPlayWhenLoaded(bool play) {
    _playWhenLoaded = play;
    _pressedWhileOpening = true;
  }

  /// Playing, or about to once the song has loaded.
  bool get playingOrStarting => playing || (_loading && !_needsOpen && _playWhenLoaded);

  int _slept = 0;

  void setSleepTimer(Duration? after, {bool endOfSong = false}) {
    _sleepTimer?.cancel();
    sleepAt = after == null ? null : DateTime.now().add(after);
    sleepAfterSong = endOfSong;
    if (after != null) {
      _sleepTimer = Timer(after, () {
        sleepAt = null;
        _slept++;
        pause();
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void _onCompleted() {
    _ended = true;
    // Following a Jam, its next song is what the timer keeps quiet.
    if (sleepAfterSong && _jamRate != null) return;
    if (sleepAfterSong) {
      sleepAfterSong = false;
      notifyListeners();
      return;
    }
    // The recap's song starts over for as long as its page is open.
    if (previewing) {
      unawaited(_playAt(index, resumeAt: _previewFrom));
    } else if (repeat == LoopMode.one && !(current != null && isPrank(current!))) {
      _playAt(index);
    } else if (_canCarryOn) {
      unawaited(_carryOn(current!));
    } else if (repeat == LoopMode.off && _order.length == 1) {
      unawaited(_rest());
    } else {
      _advance();
    }
  }

  /// Songs to carry on with after the last one (the radio setting); none when
  /// it is off or nothing is found. [findMoreMusic] is null in most tests.
  Future<List<Track>> Function(Track last)? findMoreMusic;
  bool Function()? carryOnWanted;
  bool _alone = false;

  bool get _canCarryOn {
    final song = current;
    return findMoreMusic != null &&
        (carryOnWanted?.call() ?? false) &&
        repeat == LoopMode.off &&
        !_alone &&
        !previewing &&
        !_offlineMode &&
        song != null &&
        !song.isRadio &&
        !song.isPodcast &&
        _nextPlayable() == null;
  }

  /// The songs to carry on with, looked up while the last one still plays.
  (String, Future<List<Track>>)? _ahead;

  Future<List<Track>> _lookAhead(Track last) {
    if (_ahead case (final id, final songs) when id == last.id) return songs;
    final songs = findMoreMusic!(last).then<List<Track>>((found) => found, onError: (Object e) {
      debugPrint('Could not look for more music: $e');
      return const <Track>[];
    });
    _ahead = (last.id, songs);
    return songs;
  }

  /// As [_lookAhead], and once more when that had found nothing earlier on:
  /// the internet may be back.
  Future<List<Track>> _moreAfter(Track last) async {
    final earlier = _ahead?.$1 == last.id;
    final songs = await _lookAhead(last);
    if (songs.isNotEmpty || !earlier || _ahead?.$1 != last.id) return songs;
    _ahead = null;
    return _lookAhead(last);
  }

  /// Next on the last song: the radio that would follow it starts now. The
  /// song plays on until it is there.
  Future<void> _skipToMore(Track last) async {
    if (_skippingAhead) return;
    _skippingAhead = true;
    final generation = _generation, paused = _pauses, slept = _slept;
    try {
      final songs = await _moreAfter(last);
      if (generation != _generation || _slept != slept) return;
      if (_nextPlayable() != null) return await _advance();
      if (_pauses == paused && _canCarryOn) await _playMore(last, songs);
    } finally {
      _skippingAhead = false;
    }
  }

  bool _skippingAhead = false;

  /// Whether there was anything new in [songs] to play.
  Future<bool> _playMore(Track last, List<Track> songs) async {
    final heard = {for (final t in queue) t.id};
    final fresh = [for (final t in songs) if (!heard.contains(t.id) && canPlay(t)) t];
    if (fresh.isEmpty) return false;
    _ahead = null;
    // The radio carrying on by itself isn't you picking something.
    final picked = playRequests;
    final playing = playQueue(fresh, start: 0, shuffled: false, from: tr('Mix • {0}', [last.title]));
    playRequests = picked;
    await playing;
    return true;
  }

  Future<void> _carryOn(Track last) async {
    final generation = _generation;
    final slept = _slept;
    final paused = _pauses;
    buffering = true;
    playing = false;
    notifyListeners();
    final songs = await _moreAfter(last);
    // Something else was played, or the sleep timer ran out meanwhile.
    if (generation != _generation || playing) return;
    buffering = false;
    // Paused while looking: nothing starts.
    if (_pauses != paused) {
      notifyListeners();
      return;
    }
    // A sleep timer set during the lookup counts too, as does "end of song":
    // that song has ended.
    if (_slept != slept || sleepAfterSong) {
      sleepAfterSong = false;
      notifyListeners();
      return;
    }
    // Added to the queue meanwhile: that comes first.
    if (_nextPlayable() != null) return _advance();
    // The settings may have changed while looking.
    if (repeat == LoopMode.one) return _playAt(index);
    if (repeat == LoopMode.all) return _advance();
    if (!(carryOnWanted?.call() ?? false) || _offlineMode) {
      if (_order.length == 1) return _rest();
      notifyListeners();
      return;
    }
    if (await _playMore(last, songs)) return;
    if (_order.length == 1) return _rest();
    notifyListeners();
  }

  /// Like Spotify when a song played on its own ends: back at its start,
  /// paused. Play opens it again.
  Future<void> _rest() async {
    _needsOpen = true;
    _resumeAt = null;
    position = Duration.zero;
    playing = false;
    buffering = false;
    _updateSessionTimer();
    _saveSession();
    notifyListeners();
    await _stopPlayer();
  }

  String _explain(Track track) {
    // A file, or nothing fetched at all: no server is to blame.
    if (_playingFile) return tr('Couldn’t play this song. Press Play to retry.');
    if (_offlineMode) return _unavailableOffline;
    if (track.origin == TrackOrigin.musify) {
      return tr('Couldn’t reach Musify’s audio server.');
    }
    if (track.origin == TrackOrigin.archive &&
        !(resolver.archive?.signedIn ?? false)) {
      return tr(
        'Some archive.org items require signing in under Settings → Search & sources.',
      );
    }
    return tr('Couldn’t play this song. Press Play to retry.');
  }

  bool _canRetryStream(Track track) =>
      !_offlineMode &&
      !_playingFile &&
      track.openedFile == null &&
      !_retried &&
      resolver.needsResolve(_source(track));

  Future<void> _retryStream(
    Track track, {
    required Duration at,
    bool play = true,
  }) async {
    // A link the site itself gave is yt-dlp's to replace, which then still has
    // its own second try.
    _retried = !DirectStreams.isDirect(_playingFormat);
    _links.remove(track.id);
    await _playAt(
      index,
      fresh: true,
      play: play,
      excludeFormat: _playingFormat,
      resumeAt: at,
    );
  }

  int _failuresInARow = 0;

  /// The first place the engine told of the song on, to see it move.
  Duration? _startedAt;
  bool _moved = false;

  /// Where it was told to start.
  Duration? _openedAt;

  /// Where you are in the song. A stream can open and then give nothing: its
  /// position says zero, while you were further.
  Duration get _place => _resumeAt ?? (_moved ? position : _openedAt ?? position);

  /// Where the network last cut a song off, and how many tries in a row that
  /// has had since.
  (String, Duration, int)? _cut;

  /// How long to wait before each try.
  List<Duration> reconnectWaits = const [Duration.zero, Duration(seconds: 3), Duration(seconds: 8)];

  /// The engine reports the end of a song also when its connection is gone.
  /// A length can be a wrong guess: cut off at the same place again, that is
  /// the song's end.
  bool get _cutOff {
    final song = current;
    if (song == null || _playingFile || _offlineMode || previewing || song.openedFile != null || song.remix != null) return false;
    // A station has no end.
    if (song.isRadio) return true;
    final media = _player.state.playlist.medias;
    if (media.isNotEmpty && !media.first.uri.startsWith('http')) return false;
    final at = _place;
    if (at < const Duration(seconds: 5) || duration - at < const Duration(seconds: 10)) return false;
    if (song.duration case final listed? when listed - at < const Duration(seconds: 10)) return false;
    return switch (_cut) {
      (final id, final before, _) when id == song.id => (at - before).abs() > const Duration(seconds: 2),
      _ => true,
    };
  }

  /// Opens the song again where it was cut off.
  Future<void> _reconnect() async {
    final song = current!;
    _handover?.cancel();
    if (!await _tryAgain(song, play: true)) {
      await _failPlayback(song, error: 'cut off', play: _playWhenLoaded);
    }
  }

  /// False when the song has had its tries.
  Future<bool> _tryAgain(Track song, {required bool play}) async {
    final at = _place;
    final tries = switch (_cut) {
      // It played on for a while in between: that one is made up for.
      (final id, final before, final n) when id == song.id && (song.isRadio ? at < const Duration(seconds: 30) : (at - before).abs() < const Duration(seconds: 20)) => n,
      _ => 0,
    };
    if (tries >= reconnectWaits.length || _offlineMode) return false;
    _cut = (song.id, at, tries + 1);
    final gen = ++_generation;
    _openingMedia = false;
    _playWhenLoaded = play;
    _loading = true;
    buffering = true;
    playing = false;
    _resumeAt = song.isRadio ? null : at;
    notifyListeners();
    await _stopPlayer();
    if (reconnectWaits[tries] > Duration.zero) await Future<void>.delayed(reconnectWaits[tries]);
    // Something else was picked while waiting.
    if (gen != _generation) return true;
    _retried = false;
    _links.remove(_source(song).id);
    await _playAt(index, fresh: true, play: _playWhenLoaded, resumeAt: song.isRadio ? null : _resumeAt);
    return true;
  }

  /// Whether the internet can be reached; asked before a song that failed is
  /// passed over. Null in most tests.
  Future<bool> Function()? hasInternet;

  /// On past a song that failed. Without internet the songs after it would
  /// only fail too: then the next one on this device, or nothing.
  Future<void> _passOver(int generation, int pauses) async {
    final online = await hasInternet?.call() ?? true;
    if (!autoSkip || generation != _generation || pauses != _pauses) return;
    if (online) return _canCarryOn ? _carryOn(current!) : _advance();
    for (var i = index + 1; i < _order.length; i++) {
      if (!user.blocks(_order[i]) && user.playableFile(_order[i]) != null) return _playAt(i);
    }
    lastError = tr('No internet');
    notifyListeners();
  }

  Stream<Track> _thenBorrowed(Stream<Track>? online, Track track, Future<Track?> Function(Track, bool Function()) borrow, Track? previous, {bool forRemix = false}) async* {
    if (online != null) {
      final choices = StreamIterator(online);
      try {
        while (await choices.moveNext().timeout(const Duration(seconds: 25))) {
          yield choices.current;
        }
      } catch (_) {
        // A search that failed or hung still leaves your other devices.
      } finally {
        unawaited(choices.cancel());
      }
    }
    // A whole file may be on its way, so it gets far longer than a search.
    final copy = await borrow(track, () => _borrowFor != _generation);
    if (copy == null || copy.uri == previous?.uri) return;
    final file = copy.path ?? copy.uri;
    if (forRemix && file != null && !await fileFits(file, track.duration, fileLength)) return;
    yield copy;
  }

  /// Before giving up on a song: play it from another source. True when that
  /// happened, or the listener moved on while looking.
  Future<bool> _playElsewhere(Track track, {required bool play}) async {
    if (track.openedFile != null || _offlineMode || _playingFile ||
        track.isLocal || track.isPodcast || (track.remix?.source.isLocal ?? false)) {
      return false;
    }
    final previous = _replacements.remove(track.id);
    if (_fallbacks?.$1 != track.id) {
      _stopFallbacks();
      // For a remix, another copy of the recording it was made from.
      final original = track.remix == null ? null : user.sourceOf(track);
      var choices = (track.isRadio
              ? findRadioAlternatives?.call(track)
              : findReplacements?.call(original ?? track))
          ?.where((choice) => choice.uri != previous?.uri && (original == null || sameLength(original.duration, choice.duration)))
          .take(3);
      final borrow = track.isRadio ? null : borrowFromPaired;
      if (borrow != null) choices = _thenBorrowed(choices, original ?? track, borrow, previous, forRemix: original != null);
      if (choices == null) return false;
      _fallbacks = (track.id, StreamIterator(choices));
    }
    final candidates = _fallbacks!.$2;
    final gen = ++_generation;
    _borrowFor = gen;
    final patience = !track.isRadio && borrowFromPaired != null ? const Duration(minutes: 4) : const Duration(seconds: 25);
    final at = track.isRadio ? null : _place;
    _openingMedia = false;
    _playWhenLoaded = play;
    _loading = true;
    buffering = true;
    playing = false;
    notifyListeners();
    Track? other;
    try {
      await _stopPlayer();
      if (await candidates.moveNext().timeout(patience)) {
        other = candidates.current;
      }
    } catch (_) {
      // Nothing to fall back on.
    }
    if (gen != _generation) return true;
    if (other == null) {
      _stopFallbacks();
      return false;
    }
    _replacements[track.id] = other;
    _links.remove(track.id);
    _retried = false;
    // A seek during the lookup has the last word, including one to zero.
    await _playAt(index, fresh: true, play: _playWhenLoaded,
        resumeAt: track.isRadio ? null : _resumeAt ?? at);
    return true;
  }

  bool _retryUnreadableDownload(Track track, String error) {
    final path = _playingFilePath;
    if (path == null || track.isLocal || track.openedFile != null ||
        !_unreadableAudio.hasMatch(error)) {
      return false;
    }
    // A remix plays its original's download.
    final song = track.remix == null ? track : user.sourceOf(track);
    final original = user.stored(song.id);
    // Offline it is the only copy there is: setting it aside would just take
    // the song away.
    if (_offlineMode || original == null || !user.markDownloadUnreadable(song, path)) return false;
    onUnreadableDownload?.call(original);
    _retried = false;
    return true;
  }

  /// Downloads taken back once this session: a broken one isn't tried forever.
  final _trustedAgain = <String>{};

  Future<void> _failPlayback(Track track, {required String error, bool play = true}) async {
    _playWhenLoaded = play;
    // Not worth another try or another copy: on to your song.
    if (isPrank(track)) return _advance();
    if (_cut case (final id, _, _) when id == track.id && !_playingFile) {
      if (await _tryAgain(track, play: play)) return;
    }
    if (_retryUnreadableDownload(track, error)) {
      await _playAt(index, fresh: true, play: play, resumeAt: _place);
      return;
    }
    // It can't be had online either (blocked where you are, say): your own
    // file, even one that gave trouble, goes before another copy.
    final song = track.remix == null ? track : user.sourceOf(track);
    if (!_playingFile && track.openedFile == null && !song.isLocal && _trustedAgain.add(song.id) && user.trustDownload(song)) {
      _retried = false;
      await _playAt(index, fresh: true, play: play, resumeAt: _place);
      return;
    }
    // The FLAC didn't play: another source's, or the song as it is.
    if (_flacIds.remove(track.id)) {
      final copy = _replacements.remove(track.id);
      _links.remove(track.id);
      if (copy != null) flac?.failed(copy.origin);
      _retried = false;
      await _playAt(index, fresh: true, play: play, resumeAt: _place);
      return;
    }
    // Nor did the explicit copy.
    if (_explicitIds.remove(track.id)) {
      _replacements.remove(track.id);
      _links.remove(track.id);
      explicit?.failed(track.id);
      _retried = false;
      await _playAt(index, fresh: true, play: play, resumeAt: _place);
      return;
    }
    if (await _playElsewhere(track, play: play)) return;
    final failedGeneration = ++_generation;
    _openingMedia = false;
    _loading = false;
    _needsOpen = true;
    position = _resumeAt ??= _place;
    _links.remove(track.id);
    lastError = _explain(track);
    playing = false;
    buffering = false;
    _updateSessionTimer();
    notifyListeners();
    try {
      await _stopPlayer();
    } catch (_) {
      // The failed track can still be reopened from its saved position.
    }
    // With repeat-all the last song wraps to the first, but if every song in
    // the queue fails (e.g. the network is down) stop instead of looping.
    _failuresInARow++;
    final wraps = repeat == LoopMode.all &&
        _order.length > 1 &&
        _failuresInARow < _order.length;
    if (autoSkip &&
        _playWhenLoaded &&
        failedGeneration == _generation &&
        (index < _order.length - 1 || wraps)) {
      final paused = _pauses;
      Future.delayed(const Duration(seconds: 2), () {
        if (autoSkip && failedGeneration == _generation && paused == _pauses) unawaited(_passOver(failedGeneration, paused));
      });
    }
  }

  /// Refresh a failed stream once before reporting the failure.
  Future<void> _onError(String error) async {
    // Trouble reading ahead isn't this song's: it is dealt with when its
    // turn comes.
    if (_appended case (_, final next, _) when error.contains(next.uri)) return;
    final track = current;
    final generation = _generation;
    if (track == null || _needsOpen) return;
    if (_loading) {
      if (_openingMedia &&
          (_openingFailure.hasMatch(error) || _isNetworkHiccup(error))) {
        _openingError ??= error;
      }
      return;
    }
    if (await _recoverAudioEffects(error) || generation != _generation) return;
    // A bad spot in a file is reported, and the engine plays on past it: that
    // is no reason to give up on the song, let alone on its download. Nor is
    // one reported as the file ends, or while it is paused.
    if (_playingFile && position > Duration.zero) {
      final at = position;
      await Future.delayed(const Duration(seconds: 3));
      if (generation != _generation || !playing || position > at + const Duration(seconds: 1)) return;
    }
    // Give native reconnect a short window if playback had already started.
    final positionAtError = _place;
    final hiccup =
        !_offlineMode &&
        !_playingFile &&
        _isNetworkHiccup(error) &&
        positionAtError > Duration.zero;
    if (hiccup) {
      await Future.delayed(const Duration(seconds: 5));
      if (generation != _generation ||
          position > positionAtError + const Duration(seconds: 1)) {
        return;
      }
    }
    // It was playing: the network, not the song. That gets more than one try.
    if (hiccup && track.remix == null && await _tryAgain(track, play: _playWhenLoaded)) return;
    if (generation != _generation) return;
    if (_canRetryStream(track) || (hiccup && !_retried && !track.isRadio)) {
      await _retryStream(track, at: positionAtError, play: _playWhenLoaded);
      return;
    }
    await _failPlayback(track, error: error, play: _playWhenLoaded);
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
    bool alone = false,
    Duration? startAt,
    /// The recap's music, not something you picked.
    bool preview = false,
  }) async {
    if (tracks.isEmpty) return;
    // Music you didn't pick (the recap's, a Jam you listen along to) doesn't
    // count.
    if (!preview) _picked();
    // In someone's Jam, playing a song puts that song into the Jam.
    if (!preview && jamPlay != null) {
      final tapped = start != null ? tracks[start.clamp(0, tracks.length - 1)] : (shuffled ?? _shuffleWanted) ? tracks[Random().nextInt(tracks.length)] : tracks.first;
      if (jamPlay!(tapped)) return;
    }
    // Playing something yourself ends the music behind the recap for good.
    // Like Spotify, shuffle is a mode: new queues follow it unless told otherwise.
    shuffled ??= _shuffleWanted;
    tracks = tracks.map(user.resolveForDisplay).toList();
    final first = tracks[(start ?? 0).clamp(0, tracks.length - 1)];
    // A blocked artist's song you tap stays silent, like on Spotify.
    if (start != null && user.blocks(first)) return onBlocked?.call();
    final tappedCanPlay = !_offlineMode || start == null || canPlay(first);
    final playable = tracks
        .where(
          (track) =>
              !user.blocks(track) &&
              (_offlineMode
                  ? (start != null && identical(track, first)
                        ? tappedCanPlay
                        : user.playableFileForDisplay(track) != null)
                  : track.isPlayable),
        )
        .toList();
    if (playable.isEmpty && tracks.any(user.blocks)) return onBlocked?.call();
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
    if (!preview) {
      // A new, accepted selection isn't part of restoring a preview.
      _restoringPreview = null;
      if (previewing) {
        previewing = false;
        _beforePreview = null;
      }
    }
    playingFrom = from;
    playingContext = context;
    shuffle = shuffled;
    smartShuffle = shuffled && _smartWanted && !preview && canSmartShuffle;
    _alone = alone;
    // Songs added with "Add to queue" stay next, like Spotify (the recap's
    // background music doesn't take them along).
    _queue.replace(order, playable, waiting: preview || alone ? const [] : _queue.waiting, after: ready);
    _failuresInARow = 0; // a new queue gets its own chances
    _savedQueue = null;
    // (A start in the middle is carrying something on, not a new pick.)
    if (!preview && startAt == null) {
      if (_prankFor(order[ready]) case final prank?) _queue.insertOnce(ready, prank);
    }
    await _playAt(ready, resumeAt: startAt);
  }

  Future<void> playOne(Track t) => playQueue([t]);

  /// Which queue this is: skipping within it keeps the number, anything that
  /// puts another in its place changes it (the recap's music included).
  int get queueSerial => _queue.serial;

  /// What started the queue, set by who did; null for any other queue.
  Object? get queueOwner => _queue.owner;
  set queueOwner(Object? owner) => _queue.owner = owner;

  /// Adds to the queue numbered [queue] songs of the same, found since.
  /// Nothing once another has taken its place, or in a Jam.
  void mixIn(List<Track> more, {required int queue}) {
    if (queueSerial != queue || previewing || jamOn) return;
    final add = more.map(user.resolveForDisplay).where((t) => !user.blocks(t) && canPlay(t)).toList();
    if (!_queue.mixIn(add, shuffle: shuffle)) return;
    _savedQueue = null;
    _prefetch();
    _saveSession();
    notifyListeners();
  }

  /// Goes up each time you pick something to play, so that a link still being
  /// looked up can tell you have moved on.
  @override
  int playRequests = 0;

  /// Whether what is playing now follows someone else's Jam.
  bool Function()? followingJam;

  /// Adds songs to the queue like Spotify: after anything already added to
  /// the queue but before the rest of the album/playlist. [next] puts them
  /// first instead ("Play next").
  @override
  void addToQueue(Track t, {bool next = false}) =>
      addAllToQueue([t], next: next);

  /// A guest's songs go to the Jam instead: set when this device is in
  /// someone's Jam, it says whether it took them.
  bool Function(List<Track> tracks, {bool next})? jamTakeover;

  /// Likewise for playing a song: in a Jam it goes there instead, and says
  /// whether it did (not for radio and podcasts, which a Jam can't carry).
  bool Function(Track tapped)? jamPlay;

  /// While this device plays along in someone's Jam, the skip buttons are the
  /// Jam's; says whether they were.
  bool Function({required bool back})? jamSkip;

  void addAllToQueue(List<Track> tracks, {bool next = false}) {
    if (jamTakeover?.call(tracks, next: next) ?? false) return;
    // The same check as playQueue, so both agree about downloads.
    final add = tracks.map(user.resolveForDisplay).where(canPlay).toList();
    if (add.isEmpty) return;
    if (_order.isEmpty) {
      playQueue(add);
      return;
    }
    final at = _queue.addToQueue(add, next: next);
    _changedByYou();
    _savedQueue = null;
    if (at == index + 1) _prefetch();
    _saveSession();
    notifyListeners();
  }

  @override
  void removeAt(int i) {
    if (!_queue.removeAt(i)) return;
    _changedByYou();
    _savedQueue = null;
    _saveSession();
    notifyListeners();
  }

  /// Removes the songs added with "Add to queue" that haven't played yet.
  void clearQueued() {
    final before = _queue.content;
    if (!_queue.clearQueued()) return;
    _cleared = (_queue.missingSince(before), _queue.serial);
    _changedByYou();
    _savedQueue = null;
    _saveSession();
    notifyListeners();
  }

  (QueueCleared, int)? _cleared;

  /// Whether [undoClear] still has something to bring back.
  bool get canUndoClear => _cleared != null && _cleared!.$2 == _queue.serial;

  /// Brings back what was last cleared, unless another queue plays by now.
  void undoClear() {
    final cleared = _cleared;
    _cleared = null;
    if (cleared == null || cleared.$2 != _queue.serial) return;
    _queue.bringBack(cleared.$1);
    _changedByYou();
    _savedQueue = null;
    _prefetch();
    _saveSession();
    notifyListeners();
  }

  /// Moves a queue entry (indexes as in [queue]).
  @override
  void move(int from, int to) {
    if (!_queue.move(from, to)) return;
    _changedByYou();
    _savedQueue = null;
    _saveSession();
    notifyListeners();
  }

  /// Removes the rest of the album/playlist; songs added to the queue stay.
  void clearUpNext() {
    final before = _queue.content;
    if (!_queue.clearUpNext()) return;
    _cleared = (_queue.missingSince(before), _queue.serial);
    _changedByYou();
    _savedQueue = null;
    _saveSession();
    notifyListeners();
  }

  Future<void> jumpTo(int i) {
    playRequests++;
    if (i < 0 || i >= _order.length || !canPlay(_order[i])) return _playAt(i);
    final at = _queue.keepQueuedAfter(i);
    if (at != i) _savedQueue = null;
    return _playAt(at);
  }

  /// ⌘R in Now Playing: fetches the current song again, from its own source,
  /// and carries on where it was.
  Future<void> reload() async {
    final song = current;
    if (song == null || _loading) return;
    if (_needsOpen) {
      // A song that failed is tried again; a paused, restored one stays put.
      if (lastError != null) await toggle();
      return;
    }
    _links.remove(song.id);
    _replacements.remove(song.id);
    _flacIds.remove(song.id);
    _explicitIds.remove(song.id);
    _stopFallbacks();
    await _playAt(index, fresh: true, play: playing, resumeAt: song.isRadio ? null : position);
  }

  Future<void> toggle() async {
    if (current == null) return;
    // Paused when you blocked its artist: play goes on to the next one.
    if (!playingOrStarting && !previewing && user.blocks(current!)) {
      if (_nextPlayable() == null) return onBlocked?.call();
      return _advance();
    }
    if (_needsOpen) {
      final song = current!;
      // Not one that just failed: that is being tried again.
      if (lastError == null) {
        if (_prankFor(song) case final prank?) {
          if (_resumeAt case final at?) _afterPrank = (song, at);
          final at = index;
          _queue.insertOnce(at, prank);
          // Set as is: going there would count as leaving your song.
          index = at;
          _savedQueue = null;
          return _playAt(at);
        }
      }
      return _playAt(index, resumeAt: _resumeAt);
    }
    if (_loading) return playingOrStarting ? pause() : play();
    // After the queue ended, play starts the last song again.
    if (!playing && (_player.state.completed || _endedEarly)) return _playAt(index);
    _playWhenLoaded = !playing;
    if (playing) _pauses++;
    await _player.playOrPause();
  }

  /// Plays / pauses (media keys, headphone buttons, notification).
  @override
  Future<void> play() async {
    if (current == null || playing) return;
    if (_loading && !_needsOpen) {
      _setPlayWhenLoaded(true);
      return;
    }
    return toggle();
  }

  /// Goes up each time a pause is asked for, also while nothing plays.
  int get pauses => _pauses;
  int _pauses = 0;

  @override
  Future<void> pause() async {
    _pauses++;
    if (_loading) _setPlayWhenLoaded(false);
    // Kept for a stream that fails while paused: it stays paused.
    _playWhenLoaded = false;
    if (playing) await _player.pause();
  }

  bool _ducked = false;
  double _fade = 1;
  String _af = '';
  bool audioEffectsBypassed = false;

  /// A build of libmpv can reject a filter. Retry this track without effects
  /// instead of reporting a broken song or skipping it.
  Future<bool> _recoverAudioEffects(String error) async {
    if (!_audioFilterFailure.hasMatch(error)) {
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
    final wasPlaying = playingOrStarting;
    await native.setProperty('af', '');
    if (gen == _generation && !_needsOpen) {
      await _playAt(index, play: wasPlaying, resumeAt: at);
    }
    notifyListeners();
    return true;
  }

  int fadeSeconds = 0;

  /// Songs and podcasts each have a speed of their own. A radio station is
  /// live and has none.
  double musicSpeed = 1, podcastSpeed = 1;
  double speedOf(Track? t) => t == null ? musicSpeed : t.isRadio ? 1 : t.isPodcast ? podcastSpeed : musicSpeed;
  double get speed => speedOf(current);

  /// The speed for what is loaded, which [current] can be ahead of.
  double _ownSpeed = 1;

  Future<void> _applyVolume() =>
      _player.setVolume(volume * (_ducked ? 0.3 : 1) * _fade * _level);

  /// Set once at startup; without it songs play as they are.
  LoudnessService? loudness;
  bool _normalize = false;

  /// What "Normalize volume" does to the current song: one level throughout.
  double _level = 1;
  /// What plays now, and of which song.
  (String, Media)? _openMedia;

  double _levelFor(Track? t) {
    if (!_normalize || loudness == null || t == null) return 1;
    return LoudnessService.volumeFactor(_loudnessFor(t));
  }

  /// The level in use, as a factor on the volume.
  @visibleForTesting
  double get level => _level;

  static String? _albumOf(Track t) =>
      t.isRadio || t.isPodcast || t.album == 'Unknown album' ? null : t.albumId ?? t.album.toLowerCase();

  /// A name alone isn't enough: two artists may each have a "Greatest Hits".
  /// Without a source's id, the artist has to agree, or for your own files the
  /// folder, as on a compilation.
  static bool _sameAlbum(Track a, Track b) {
    final album = _albumOf(a);
    if (album == null || album != _albumOf(b)) return false;
    if (a.albumId != null) return a.origin == b.origin;
    if (a.albumKey == b.albumKey) return true;
    String? folder(Track t) => t.isLocal && t.path != null ? p.dirname(t.path!) : null;
    return folder(a) != null && folder(a) == folder(b);
  }

  /// The songs of [t]'s album beside it in the queue, when it is being played
  /// in order; empty otherwise.
  List<Track> _albumRun(Track t) {
    var from = index;
    if (shuffle || _albumOf(t) == null || from < 0 || from >= _order.length) return const [];
    // [t] may be the song after the current one, being measured ahead.
    if (_order[from].id != t.id) from = _order.indexWhere((s) => s.id == t.id);
    if (from < 0) return const [];
    var to = from;
    while (from > 0 && _sameAlbum(_order[from - 1], _order[from])) {
      from--;
    }
    while (to + 1 < _order.length && _sameAlbum(_order[to], _order[to + 1])) {
      to++;
    }
    return to > from ? _order.sublist(from, to + 1) : const [];
  }

  /// The album's level in use, so it doesn't move with every song measured.
  (String, Loudness)? _albumLevel;

  /// An album played in order gets one level for all of it, so its quiet songs
  /// stay quieter than its loud ones. Other songs have their own.
  Loudness? _loudnessFor(Track t) {
    final l = loudness!;
    final run = _albumRun(t);
    if (run.isEmpty) return l.of(t.id);
    final now = LoudnessService.combined([for (final s in run) ?l.of(s.id)]);
    if (now == null) return null;
    final album = '${_albumOf(t)}|${run.first.id}';
    final held = _albumLevel;
    if (held != null && held.$1 == album) {
      final before = LoudnessService.decibels(held.$2);
      // Small changes are left; one that keeps a raised level from clipping isn't.
      if ((LoudnessService.decibels(now) - before).abs() < 1.5 && (before <= 0 || before <= -now.peak)) return held.$2;
    }
    _albumLevel = (album, now);
    return now;
  }

  /// Called as [t] starts.
  Future<void> _levelSong(Track t, Media media) async {
    _openMedia = (t.id, media);
    final level = _levelFor(t);
    if (level != _level) {
      _level = level;
      await _applyVolume();
    }
    _measure(t, media);
  }

  /// Stations never end, and reading a long stream just for this costs too
  /// much; podcasts keep the level they have.
  bool _worthMeasuring(Track t, Media media) =>
      !t.isRadio && !t.isPodcast && !(media.uri.startsWith('http') && (t.duration?.inMinutes ?? 0) > 15);

  void _measure(Track t, Media media) {
    final l = loudness;
    if (!_normalize || l == null) return;
    if (!_worthMeasuring(t, media)) return _measureNext();
    final known = l.of(t.id) != null;
    l.measure(t.id, media, wanted: () => _levelWanted(t.id, media)).then((result) {
      // A level that changed well into a song would be heard.
      if (!known && result != null && current?.id == t.id && position < const Duration(seconds: 8)) {
        _level = _levelFor(t);
        _applyVolume().ignore();
      }
      _measureNext();
    });
  }

  /// Whether a song waiting to be measured is still on, next, or of the album
  /// being played: songs skipped past aren't all read to their end.
  bool _levelWanted(String id, Media media) {
    if (!_normalize || _offlineMode && media.uri.startsWith('http')) return false;
    final song = current;
    if (song == null) return false;
    final next = _nextPlayable();
    return song.id == id || next != null && _order[next].id == id || _albumRun(song).any((t) => t.id == id);
  }

  /// Gets the following song's level ready before it starts.
  void _measureNext() {
    final l = loudness;
    if (!_normalize || l == null) return;
    // An album's songs that are files here are all read, to level it as one.
    final song = current;
    for (final s in song == null ? const <Track>[] : _albumRun(song)) {
      final file = l.of(s.id) == null ? user.playableFile(s) : null;
      if (file != null) l.measure(s.id, Media(file), wanted: () => _levelWanted(s.id, Media(file))).ignore();
    }
    final i = _nextPlayable();
    if (i == null) return;
    final next = _order[i];
    if (next.isRadio || next.isPodcast || l.of(next.id) != null) return;
    final file = user.playableFile(next);
    final media = file != null ? Media(file) : _links[_source(next).id]?.$1;
    if (media != null && _worthMeasuring(next, media)) l.measure(next.id, media, wanted: () => _levelWanted(next.id, media)).ignore();
  }

  /// Off, a faster song sounds higher and a slower one deeper, like a record.
  bool preservePitch = true;
  Future<void> setPreservePitch(bool v) async {
    preservePitch = v;
    // A remix on now keeps its own; yours is back with the next song.
    if (_fx == null) await _setPitchCorrection(v);
    notifyListeners();
  }

  /// What the engine was last told; on, as it starts.
  bool _pitchCorrection = true;
  Future<void> _setPitchCorrection(bool v) async {
    final native = _player.platform;
    if (native is NativePlayer) await native.setProperty('audio-pitch-correction', v ? 'yes' : 'no');
    if (v == _pitchCorrection) return;
    _pitchCorrection = v;
    // The engine only takes it up as the speed changes.
    final rate = _fx?.speed ?? _rate;
    await _player.setRate(rate + 0.000001);
    await _player.setRate(rate);
  }

  /// The effects of the remix now loaded; null for any other song. While set,
  /// [position] and [duration] are the remix's own time, not the original's.
  RemixFx? _fx;
  List<int>? _eq;

  /// How long the engine says the loaded file is.
  Duration _rawDuration = Duration.zero;

  Duration _toSource(Duration at) => _fx?.toSource(at) ?? at;

  /// How long the loaded file is, whatever a remix cuts from it.
  Duration get sourceDuration => _rawDuration;

  /// How fast [position] moves: a remix's own time passes one second a second,
  /// whatever its speed.
  @override
  double get clockRate => _fx == null ? _rate : 1;

  /// The speed of the host while this device follows a Jam: both stay in step
  /// only at the same one.
  double? _jamRate;
  double get _rate => _jamRate ?? _practiceRate ?? _ownSpeed;

  /// Slower for a while, as the lyrics editor asks: not one of your speeds.
  /// Quiet, as it also ends while a page is being taken down.
  double? _practiceRate;
  Future<void> practiseAt(double? rate) async {
    if (rate == _practiceRate) return;
    _practiceRate = rate;
    if (_fx == null && _jamRate == null) await _player.setRate(_rate);
  }

  @override
  Future<void> followJam(double? rate) async {
    if (rate == _jamRate) return;
    _jamRate = rate;
    if (_fx == null) await _player.setRate(_rate);
    notifyListeners();
  }

  @override
  bool takeSleep() {
    if (!sleepAfterSong) return false;
    sleepAfterSong = false;
    notifyListeners();
    return true;
  }

  /// A place in what you see, in the original song's time: for its lyrics.
  Duration sourcePosition(Duration at) => _toSource(at);
  Duration fromSourcePosition(Duration at) => _fx?.fromSource(at) ?? at;

  /// Speed, pitch and filters for [t]: a remix's own, else yours again.
  Future<void> _applyEffects(Track? t) async {
    // Queued before a change was saved: what's saved now is what plays.
    final fx = t == null ? null : (previewing ? null : user.stored(t.id)?.remix?.fx) ?? t.remix?.fx;
    final before = _rate;
    _ownSpeed = speedOf(t);
    if (fx == null && _fx == null) {
      if (_rate != before) await _player.setRate(_rate);
      return;
    }
    _fx = fx;
    _fade = fx == null ? 1 : fx.fadeAt(Duration.zero, fx.lengthOf(t!.remix!.source.duration ?? Duration.zero));
    await _setPitchCorrection(fx?.preservePitch ?? preservePitch);
    // Read anew: they can be changed meanwhile.
    await _player.setRate(_fx?.speed ?? _rate);
    await _setFilters();
    await _applyVolume();
  }

  Future<void> _setFilters() async {
    final af = audioFilterGraph(eq: _eq, fx: _fx);
    if (af == _af) return;
    _af = af;
    audioEffectsBypassed = false;
    final native = _player.platform;
    if (native is NativePlayer) await native.setProperty('af', af);
  }

  /// Audio Lab changed the effects of the remix it is playing: heard at once,
  /// without starting over.
  Future<void> updatePreview(Track draft) async {
    final fx = draft.remix?.fx;
    if (fx == null || !previewing || current?.id != draft.id) return;
    final old = _fx;
    final at = _toSource(position);
    _queue.replace([draft], [draft]);
    _queue.index = 0;
    if (_needsOpen || old == null) {
      // Not open yet: it takes them from the queue then.
      duration = draft.duration ?? duration;
      return notifyListeners();
    }
    await _applyEffects(draft);
    final source = _rawDuration > Duration.zero ? _rawDuration : draft.remix!.source.duration ?? Duration.zero;
    duration = fx.lengthOf(source);
    final native = _player.platform;
    if (native is NativePlayer && (old.trimEnd != fx.trimEnd)) {
      await native.setProperty('end', fx.trimEnd == null ? 'none' : (fx.trimEnd!.inMilliseconds / 1000).toStringAsFixed(3));
    }
    // Cut away from under the playhead: back to the new start.
    if (at < fx.trimStart || (fx.trimEnd != null && at >= fx.trimEnd!)) {
      await seek(Duration.zero);
    } else {
      position = fx.fromSource(at);
      _seekRevision++;
    }
    _updateFade();
    notifyListeners();
  }

  /// Playback speed (0.5 – 2), for podcasts while one is on, else for songs.
  Future<void> setSpeed(double v) async {
    if (current?.isRadio ?? false) return;
    current?.isPodcast ?? false ? podcastSpeed = v : musicSpeed = v;
    _ownSpeed = v;
    if (_fx == null && _jamRate == null) await _player.setRate(_rate);
    notifyListeners();
  }

  /// The speeds as the settings have them, also after a backup was imported.
  void useSpeeds(double music, double podcast) {
    if (music == musicSpeed && podcast == podcastSpeed) return;
    musicSpeed = music;
    podcastSpeed = podcast;
    if (speed != _ownSpeed) setSpeed(speed).ignore();
    notifyListeners();
  }

  /// Equalizer and volume normalization, as an mpv audio filter chain.
  void setAudioEffects({required bool normalize, List<int>? eq}) {
    if (normalize != _normalize) {
      _normalize = normalize;
      final song = current;
      _level = _levelFor(song);
      _applyVolume().ignore();
      // One still on its way is measured as it opens.
      if (_openMedia case (final id, final media) when id == song?.id) _measure(song!, media);
    }
    _eq = eq;
    _setFilters().ignore();
  }

  /// Fades the volume at the start and end of a song.
  void _updateFade() {
    var f = 1.0;
    final t = current;
    final fx = _fx;
    if (fx != null && (fx.fadeIn > Duration.zero || fx.fadeOut > Duration.zero)) {
      // A remix's own fades stand in for the fade between songs.
      f = fx.fadeAt(position, duration);
    } else if (fadeSeconds > 0 &&
        t != null &&
        !t.isRadio &&
        !t.isPodcast &&
        duration.inSeconds > fadeSeconds * 3 &&
        playing) {
      final s = fadeSeconds * 1000;
      final left = ((_quiet?.end ?? duration) - position).inMilliseconds;
      final at = (position - (_quiet?.start ?? Duration.zero)).inMilliseconds;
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

  /// Finds the parts of a YouTube video that aren't the song; null when the
  /// setting is off.
  NonMusicSkips? nonMusic;
  List<SkipSegment> _skips = const [];
  DateTime _noSkipUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Where [t] is to start: after a part at its very beginning that isn't the
  /// song, so that none of it is heard. Null without one, or not known yet.
  Duration? _introEnd(Track t) {
    final video = _videoIntroEnd(t);
    final quiet = _knownSilence(t)?.start;
    if (quiet == null || quiet == Duration.zero) return video;
    return video != null && video > quiet ? video : quiet;
  }

  Duration? _videoIntroEnd(Track t) {
    if (_jamRate != null || t.remix != null || _maybeAnotherRecording(t)) return null;
    final first = nonMusic?.known(t)?.firstOrNull;
    if (first == null || first.start > const Duration(seconds: 1)) return null;
    final length = t.duration;
    // All of it: left to the usual skipping, which goes on to the next song.
    return length != null && first.end >= length - const Duration(seconds: 1) ? null : first.end;
  }

  /// Whether what plays for [t] may not be its video: another version found in
  /// its place, or a file fetched while another version is preferred. Then
  /// nothing is skipped before the length of what plays is known.
  bool _maybeAnotherRecording(Track t) =>
      (_replacements[t.id]?.id ?? t.id) != t.id ||
      (user.playableFile(t) != null || _preload?.fileFor(t.id) != null) && ((explicit?.wants(t) ?? false) || (flac?.wants(t) ?? false));

  /// The times are a video's own: not for what is longer or shorter than it.
  bool get _skipsFit {
    final expected = current?.duration;
    return expected == null || duration <= Duration.zero || (duration - expected).abs() <= NonMusicSkips.maxLengthDifference;
  }

  Future<void> _loadSkips(Track t, int gen) async {
    _skips = const [];
    final finder = nonMusic;
    // A remix cuts what it wants itself.
    if (finder == null || t.remix != null) return;
    try {
      final found = await finder.segments(t);
      if (gen == _generation && nonMusic != null) _skips = found;
    } catch (_) {
      // Played whole.
    }
  }

  /// Set when a skipped part ran to the end and nothing followed: play then
  /// starts the song again, as after playing it out.
  bool _endedEarly = false;

  /// The rest of the song is no song: it is over, with whatever that means for
  /// repeat, the sleep timer and what comes next.
  void _endEarly() {
    // Stopped first, so the engine can't report this end a second time.
    unawaited(_player.pause());
    _endedEarly = true;
    _onCompleted();
  }

  /// Reads where your files are silent; null when the setting is off.
  WaveformService? get silence => _silence;
  set silence(WaveformService? value) {
    _silence = value;
    _quiet = null;
    if (current case final song? when !_loading && !_needsOpen) unawaited(_loadSilence(song, _generation));
  }

  WaveformService? _silence;

  /// The silence around the song playing.
  Silence? _quiet;

  /// Whether the silence around [t] is skipped: not a remix's, which is cut as
  /// you made it, nor in a Jam, where the host decides.
  bool _maySkipSilence(Track t) => _silence != null && _jamRate == null && !previewing && t.remix == null && !t.isRadio && !t.isPodcast;

  Silence? _knownSilence(Track t) {
    if (!_maySkipSilence(t)) return null;
    final file = user.playableFile(t);
    return file == null ? null : _silence!.silenceOf(t.id, file);
  }

  Future<void> _loadSilence(Track t, int gen) async {
    _quiet = null;
    final file = _playingFilePath;
    if (file == null || !_maySkipSilence(t)) return;
    final found = await _silence!.readSilence(t.id, file);
    if (gen == _generation && _silence != null) _quiet = found;
  }

  /// Starts at the first sound, and is done after the last.
  void _skipSilence(Duration at) {
    final quiet = _quiet;
    if (quiet == null || _jamRate != null || previewing || !playing || _loading || DateTime.now().isBefore(_noSkipUntil)) return;
    final end = quiet.end;
    if (at < quiet.start - const Duration(milliseconds: 300)) {
      _noSkipUntil = DateTime.now().add(const Duration(seconds: 1));
      unawaited(_player.seek(quiet.start));
    } else if (end != null && at >= end) {
      _noSkipUntil = DateTime.now().add(const Duration(seconds: 1));
      _endEarly();
    }
  }

  /// Jumps over a part that isn't the song when the song reaches it.
  void _skipNonMusic(Duration at) {
    // In a Jam the host decides what is skipped.
    if (_jamRate != null) return;
    if (nonMusic == null || _skips.isEmpty || !playing || _loading || DateTime.now().isBefore(_noSkipUntil) || !_skipsFit) return;
    // Another upload playing in the video's place has other parts, however long it is.
    if (current case final song? when (_replacements[song.id]?.id ?? song.id) != song.id) return;
    for (final s in _skips) {
      if (at >= s.start && at < s.end - const Duration(milliseconds: 300)) {
        _noSkipUntil = DateTime.now().add(const Duration(seconds: 1));
        if (duration > Duration.zero && s.end >= duration - const Duration(seconds: 1)) {
          _endEarly();
        } else {
          unawaited(_player.seek(s.end));
        }
        return;
      }
    }
  }

  @override
  Future<void> seek(Duration d) async {
    _endedEarly = false;
    // Someone who goes back into such a part meant to hear it.
    _noSkipUntil = DateTime.now().add(const Duration(seconds: 4));
    if (_needsOpen || _loading) {
      // Not loaded yet (restored session, or on its way): where to start.
      _resumeAt = d;
      _seekRevision++;
      position = d;
      _changedByYou();
      _saveSession();
      notifyListeners();
      return;
    }
    final generation = _generation;
    await _player.seek(_toSource(d));
    if (generation != _generation) return;
    _seekRevision++;
    _openedAt = position = duration > Duration.zero && d > duration ? duration : d;
    if (!playing) _changedByYou();
    _saveSession();
    notifyListeners();
  }

  Future<void> setVolume(double v) async {
    volume = v.clamp(0, 100);
    if (volume > 0) _beforeMute = 100;
    onVolume?.call(volume);
    await _applyVolume();
    notifyListeners();
  }

  double _beforeMute = 100;

  /// Silence, and back to how loud it was.
  Future<void> toggleMute() async {
    if (volume == 0) return setVolume(_beforeMute);
    _beforeMute = volume;
    await setVolume(0);
  }

  @override
  Future<void> next({bool picked = true}) async {
    if (picked && (jamSkip?.call(back: false) ?? false)) return;
    if (picked) _picked();
    if (_canCarryOn) return _skipToMore(current!);
    await _advance();
  }

  void _picked() {
    if (!(followingJam?.call() ?? false)) playRequests++;
  }

  /// On to the next song, without your having asked.
  Future<void> _advance() async {
    final i = _nextPlayable();
    if (i != null) await _playAt(i);
  }

  /// Forward or back in an episode.
  Future<void> skipBy(Duration by) {
    final to = position + by;
    return seek(to.isNegative ? Duration.zero : duration > Duration.zero && to > duration ? duration : to);
  }

  /// How far an episode's two buttons go.
  static const episodeSkip = Duration(seconds: 15);

  /// The song [next] goes to.
  Track? get songAfter {
    final i = _nextPlayable();
    return i == null || i == index ? null : _order[i];
  }

  /// The song [previous] goes to without restarting this one first.
  Track? get songBefore {
    if (current?.isRadio ?? false) {
      if (index > 0) return _order[index - 1];
      return repeat == LoopMode.all && _order.length > 1 ? _order.last : null;
    }
    for (var i = index - 1; i >= 0; i--) {
      if (canPlay(_order[i])) return _order[i];
    }
    return null;
  }

  /// The previous button goes back to the song's start first; a swipe
  /// ([restart] off) goes straight to the song before.
  @override
  Future<void> previous({bool restart = true}) async {
    if (jamSkip?.call(back: true) ?? false) return;
    _picked();
    // A station has no start to go back to: previous is the station before.
    if (current?.isRadio ?? false) {
      if (index > 0) return _playAt(index - 1);
      if (repeat == LoopMode.all && _order.length > 1) {
        return _playAt(_order.length - 1);
      }
      return;
    }
    if (restart && position > const Duration(seconds: 3) || index <= 0) {
      // seek, not _player.seek: a restored session that isn't open yet
      // must also forget where it would have resumed.
      _turn++;
      await seek(Duration.zero);
    } else {
      for (var i = index - 1; i >= 0; i--) {
        if (canPlay(_order[i])) return _playAt(i);
      }
    }
  }

  void cycleRepeat() {
    repeat = LoopMode.values[(repeat.index + 1) % LoopMode.values.length];
    _changedByYou();
    if (_needsOpen) _saveSession();
    notifyListeners();
  }

  // ---------- smart shuffle ----------

  /// Shuffle's third state: songs like the list's are mixed into it.
  bool smartShuffle = false;
  bool _smartWanted = false;
  bool _smartEnabled = false;

  /// Chosen in Settings: without it the shuffle button is only on or off.
  set smartShuffleEnabled(bool value) {
    if (_smartEnabled == value) return;
    _smartEnabled = value;
    if (!value) _setSmart(false);
    notifyListeners();
  }

  int _smartEvery = 3;

  /// How many of the list's songs play between two suggestions (Settings).
  set smartShuffleEvery(int value) {
    if (_smartEvery == value) return;
    _smartEvery = value;
    if (!smartShuffle) return;
    _queue.respaceSuggestions(value);
    _savedQueue = null;
    _prefetch();
    _saveSession();
    notifyListeners();
    // Closer together, there is room for more than were found.
    unawaited(_suggest());
  }

  /// Not offline, where nothing could be suggested, nor in a Jam.
  bool get smartShuffleAvailable => _smartEnabled && !_offlineMode && !(inJam?.call() ?? false);

  /// The playing queue can have it: one of your playlists, or Liked Songs.
  bool get canSmartShuffle =>
      smartShuffleAvailable && !previewing && const ['playlist', 'liked'].contains(playingContext?.kind);

  /// Songs like [seed], for smart shuffle.
  Future<List<Track>> Function(Track seed)? similarTo;

  /// Suggestions you turned down, per list.
  Set<String> Function(String list)? turnedDown;
  void Function(String list, String song)? onTurnedDown;

  bool isSuggested(int queueIndex) => _queue.isSuggested(queueIndex);

  /// Whether it came as a suggestion and was added to the list since.
  bool isKeptSuggestion(int queueIndex) => _queue.isKept(queueIndex);

  /// A Jam's queue is everyone's: nothing is mixed into it.
  void jamChanged() {
    _syncPreload();
    if (jamOn) _setSmart(false);
  }

  void _setSmart(bool on) {
    if (on == smartShuffle) return;
    smartShuffle = on;
    _smartRun++;
    if (on) {
      _queue.keepSuggestions();
      unawaited(_suggest());
    } else {
      _queue.removeSuggestions();
      _savedQueue = null;
      _prefetch();
    }
    _saveSession();
    notifyListeners();
  }

  /// Moves on whenever lookups under way stop counting.
  int _smartRun = 0;
  (int, int)? _suggesting;

  /// Looks up songs like a few of the list's and mixes them in as they come.
  Future<void> _suggest() async {
    final ask = similarTo, list = playingContext?.key;
    final run = (_queue.serial, _smartRun);
    if (ask == null || list == null || _suggesting == run) return;
    _suggesting = run;
    bool over() => !smartShuffle || !smartShuffleAvailable || run != (_queue.serial, _smartRun);
    try {
      final seeds = [..._queue.original]..shuffle(Random());
      for (final seed in seeds.take(5)) {
        if (over()) return;
        final List<Track> found;
        try {
          found = await ask(seed);
        } catch (e) {
          debugPrint('No suggestions from a song: ${e.runtimeType}');
          continue;
        }
        if (over()) return;
        final no = turnedDown?.call(list) ?? const <String>{};
        final fits = [
          for (final t in found.map(user.resolveForDisplay))
            if (!user.blocks(t) && canPlay(t) && !no.contains(PlayQueue.nameKey(t))) t,
        ]..shuffle(Random());
        if (!_queue.suggest(fits.take(6).toList(), every: _smartEvery)) continue;
        // Found after you paused: still part of what you did.
        if (!playing) _changedByYou();
        _savedQueue = null;
        _prefetch();
        _saveSession();
        notifyListeners();
      }
    } finally {
      if (_suggesting == run) _suggesting = null;
    }
  }

  /// The suggestion was added to the list: it stays.
  void keepSuggestion(Track t) {
    _queue.keepSuggestion(t);
    _savedQueue = null;
    _saveSession();
    notifyListeners();
  }

  /// It was taken out of the list again.
  void unkeepSuggestion(Track t) {
    _queue.unkeepSuggestion(t);
    _savedQueue = null;
    _prefetch();
    _saveSession();
    notifyListeners();
  }

  /// Takes a suggestion out and doesn't offer it for this list again.
  Future<void> turnDown(int queueIndex) async {
    if (!isSuggested(queueIndex)) return;
    final song = _queue.trackAt(queueIndex);
    if (playingContext?.key case final list?) onTurnedDown?.call(list, PlayQueue.nameKey(song));
    if (queueIndex != index) return removeAt(queueIndex);
    await next();
    if (identical(current, song)) {
      // Nothing follows it: back to the song before, paused.
      var back = index - 1;
      while (back >= 0 && (user.blocks(_order[back]) || !canPlay(_order[back]))) {
        back--;
      }
      if (back < 0) return pause();
      await _playAt(back, play: false);
    }
    final left = _order.indexWhere((t) => identical(t, song));
    if (left >= 0 && left != index) removeAt(left);
  }

  /// The setting playlists follow, shown by their shuffle button.
  bool get shuffleSetting => _shuffleWanted;

  /// A playlist page's shuffle button: changes the setting, and the playing
  /// queue with it.
  /// [smart]: the page is a playlist or Liked Songs, where the button has
  /// smart shuffle as its third state.
  void toggleShuffleSetting({bool smart = false}) {
    final offered = smart && smartShuffleAvailable;
    final mix = offered && _shuffleWanted && !_smartWanted;
    final on = mix || !_shuffleWanted;
    if (shuffle != on) toggleQueueShuffle();
    _shuffleWanted = on;
    _smartWanted = mix;
    _changedByYou();
    _setSmart(mix && canSmartShuffle);
    _saveSession();
    notifyListeners();
  }

  bool get smartShuffleSetting => _shuffleWanted && _smartWanted && smartShuffleAvailable;

  /// The player's shuffle button.
  void toggleShuffle() {
    if (shuffle && !smartShuffle && canSmartShuffle) {
      _smartWanted = true;
      _changedByYou();
      _setSmart(true);
      return;
    }
    toggleQueueShuffle();
    _shuffleWanted = shuffle;
    _smartWanted = false;
  }

  /// Shuffles the songs after the current one (or restores their order),
  /// without changing the setting.
  void toggleQueueShuffle() {
    shuffle = !shuffle;
    _changedByYou();
    if (!shuffle) smartShuffle = false;
    // Songs added to the queue stay next, in their order; only the
    // album/playlist part is shuffled or put back in order.
    if (_queue.reorder(shuffle: shuffle)) {
      _savedQueue = null;
      _prefetch();
    }
    if (_needsOpen) _saveSession();
    notifyListeners();
  }

  // ---------- resume where you left off ----------

  /// Saves the queue and position (called on changes and every few seconds).
  void _saveSession() {
    if (previewing || _takingOver || sessionFile == null || current == null || current!.fromJamHost) return;
    _sessionSave ??= Timer(const Duration(milliseconds: 100), _writeSession);
  }

  File _positionFile(File queue) => File('${queue.path}.position');

  void _writeSession() {
    _sessionSave = null;
    final file = sessionFile;
    // The recap's music is not where you were.
    if (file == null || current == null || previewing || _takingOver || current!.fromJamHost) return;
    final queueChanged = _savedQueue == null;
    if (queueChanged) {
      _queueSnapshotId = DateTime.now().microsecondsSinceEpoch;
      _savedQueue = PlayQueue.withoutJamFiles({..._queue.toJson(), 'index': index});
    }
    final checkpoint = {
      'at': _listenedAt,
      'queueId': _queueSnapshotId,
      'index': index - _order.take(index).where((t) => t.fromJamHost).length,
      'positionMs': (_resumeAt ?? position).inMilliseconds,
      'from': playingFrom,
      'context': playingContext?.toJson(),
      'shuffle': shuffle,
      'shuffleWanted': _shuffleWanted,
      'smart': smartShuffle,
      'smartWanted': _smartWanted,
      'repeat': repeat.name,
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

  /// Writes the queue and the current position now (before quitting).
  Future<void> flushSession() async {
    _sessionSave?.cancel();
    _writeSession();
    await _sessionWriter.idle;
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
      _listenedAt = j['at'] as int? ?? 0;
      final safe = PlayQueue.withoutJamFiles(j);
      if (safe != null) _showSession(safe);
    } catch (e) {
      // A damaged session file: start with an empty queue, but say why.
      debugPrint('Could not restore the last session: $e');
    }
  }

  /// Puts a saved queue up, paused at its position.
  void _showSession(Map<String, dynamic> j) {
    final order = [
      for (final t in (j['order'] as List))
        user.resolveForDisplay(Track.fromJson((t as Map).cast())),
    ];
    final i = j['index'] as int? ?? 0;
    if (order.isEmpty || i < 0 || i >= order.length) return;
    _queue.restore(
      order,
      originalIds: j['original'] as List? ?? const [],
      queued: {for (final k in (j['queued'] as List? ?? const [])) k as int},
      index: i,
      suggested: j['suggested'] as List? ?? const [],
      kept: j['kept'] as List? ?? const [],
    );
    _savedQueue = null;
    playingFrom = j['from'] as String?;
    playingContext = switch (j['context']) {
      final Map c => PlayContext.fromJson(c.cast()),
      _ => null,
    };
    shuffle = j['shuffle'] as bool? ?? false;
    _shuffleWanted = j['shuffleWanted'] as bool? ?? shuffle;
    _smartWanted = j['smartWanted'] as bool? ?? false;
    smartShuffle = shuffle && j['smart'] == true && canSmartShuffle;
    if (!smartShuffle) _queue.removeSuggestions();
    // By name; sessions saved by older versions hold the position.
    repeat = switch (j['repeat']) {
      final String name => LoopMode.values.asNameMap()[name] ?? LoopMode.off,
      final int i when i >= 0 && i < LoopMode.values.length => LoopMode.values[i],
      _ => LoopMode.off,
    };
    _resumeAt = Duration(milliseconds: j['positionMs'] as int? ?? 0);
    position = _resumeAt!;
    // Not by [i]: taking suggestions out moves the places.
    duration = current?.duration ?? Duration.zero;
    _needsOpen = true;
    notifyListeners();
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _syncNext();
    _syncPreload();
    // Cheap: only writes when the song or queue shape changed.
    final key =
        '$index/${_order.length}/${current?.id}/$playing/$shuffle/$repeat';
    if (key != _lastSavedKey && current != null && !_needsOpen) {
      _lastSavedKey = key;
      _listenedAt = DateTime.now().millisecondsSinceEpoch;
      _saveSession();
    }
  }

  String? _lastSavedKey;

  /// When you last played, paused or changed the queue here (milliseconds).
  int _listenedAt = 0;

  /// A change that leaves the song and the queue's length as they were, such
  /// as a seek while paused: a paired device takes it over only as the newer.
  void _changedByYou() => _listenedAt = DateTime.now().millisecondsSinceEpoch;

  /// A queued song's file moved.
  void replaceTrack(String id, Track next) {
    _queue.swap(id, next);
    _savedQueue = null;
    _lastSavedKey = null;
    _saveSession();
    notifyListeners();
  }

  // ---- music behind the yearly recap ----
  /// True while songs play behind the recap: they aren't remembered, counted
  /// or handed to your other devices, and what was queued comes back after.
  bool previewing = false;
  int _previewTurn = 0;
  int? _restoringPreview;

  /// Restoring the interrupted queue also moves the playhead; none of those
  /// changes are ordinary listening. A new accepted queue ends this boundary.
  bool get previewAudio => previewing || _restoringPreview != null;
  Duration? _previewFrom;
  Map<String, dynamic>? _beforePreview;
  bool _playAfterPreview = false;

  /// Whether a Jam is on: its music is everyone's, so the recap leaves it be.
  bool Function()? inJam;

  /// Plays [t] behind the recap from [at], in place of what you are listening
  /// to, which comes back afterwards.
  Future<void> preview(Track t, {Duration? at}) async {
    // One that can't play leaves your own music as it is.
    final song = user.resolveForDisplay(t);
    if (!canPlay(song)) {
      if (user.blocks(song)) onBlocked?.call();
      return;
    }
    _previewTurn++;
    final entering = !previewing;
    if (entering) {
      if (inJam?.call() ?? false) return;
      _restoringPreview = null;
      _playAfterPreview = playing || (_loading && _playWhenLoaded);
      _beforePreview = sessionSnapshot();
      // Saved now: nothing is until you're back.
      _sessionSave?.cancel();
      _writeSession();
      previewing = true;
    }
    if (!entering && current?.id == t.id && playing) return;
    _previewFrom = at;
    await playQueue([t], startAt: at, preview: true);
  }

  /// Stops that music and puts back what was queued before it, playing again
  /// if it was.
  Future<void> endPreview() async {
    if (!previewing) return;
    final turn = ++_previewTurn;
    final gen = ++_generation;
    _stopFallbacks();
    _cancelStreamRequests();
    await _stopPlayer();
    // You started something else, or the recap a song, meanwhile: that stays.
    if (turn != _previewTurn || gen != _generation || !previewing) return;
    _restoringPreview = turn;
    previewing = false;
    final before = _beforePreview;
    final resume = _playAfterPreview;
    _beforePreview = null;
    // The superseded opening exits at its generation guard; it won't do
    // this cleanup itself, and an empty or paused queue won't open again.
    _loading = false;
    _openingMedia = false;
    _openingError = null;
    buffering = false;
    playing = false;
    _needsOpen = true;
    _updateSessionTimer();
    try {
      if (before != null) {
        _showSession(before);
      } else {
        _queue.replace([], []);
        _queue.index = -1;
        _resumeAt = null;
        position = Duration.zero;
        duration = Duration.zero;
      }
      if (turn != _previewTurn || gen != _generation) return;
      _savedQueue = null;
      _lastSavedKey = null;
      // Paused, nothing is opened that would take the draft's effects off.
      await _applyEffects(current);
      if (turn != _previewTurn || gen != _generation) return;
      notifyListeners();
      // Unless you have started something else in the meantime.
      if (before != null && resume && gen == _generation) await play();
    } finally {
      if (_restoringPreview == turn) _restoringPreview = null;
    }
  }

  // ---- sync between your devices ----
  @override
  Map<String, dynamic>? sessionSnapshot() {
    if (current == null || previewing) return null;
    return {
      ..._queue.toJson(),
      // Plain data, as it goes over the network (the queue holds Tracks).
      'order': [for (final t in _queue.order) t.toJson()],
      'at': playing ? DateTime.now().millisecondsSinceEpoch : _listenedAt,
      'index': index,
      'positionMs': (_resumeAt ?? position).inMilliseconds,
      'from': playingFrom,
      'context': playingContext?.toJson(),
      'shuffle': shuffle,
      'shuffleWanted': _shuffleWanted,
      'smart': smartShuffle,
      'smartWanted': _smartWanted,
      'repeat': repeat.name,
      'play': _turn,
    };
  }

  @override
  Future<void> adoptSession(Map<String, dynamic> session) async {
    if (playing || _loading || previewing) return;
    await _replaceSession(session);
  }

  /// How long another device's song may take to start here. Looking up
  /// its link alone can take ten seconds or more.
  Duration handoffTimeout = const Duration(seconds: 30);

  @override
  bool get jamOn => inJam?.call() ?? false;

  /// A handoff is on its way: nothing is saved until it has worked.
  bool _takingOver = false;

  @override
  Future<bool?> takeSession(Map<String, dynamic> session, {int? since}) async {
    if (since != null && playRequests != since) return null;
    if (previewing || jamOn || _takingOver) return false;
    // Nothing here is touched for a song this device can't play now.
    try {
      final song = (session['order'] as List)[session['index'] as int? ?? 0] as Map;
      if (!canPlay(user.resolveForDisplay(Track.fromJson(song.cast())))) return false;
    } catch (_) {
      return false;
    }
    _takingOver = true;
    try {
      return await _takeOver(session);
    } finally {
      _takingOver = false;
      // Whatever is on now, ours or what you picked meanwhile.
      _savedQueue = null;
      _lastSavedKey = null;
      _saveSession();
    }
  }

  Future<bool?> _takeOver(Map<String, dynamic> session) async {
    final before = sessionSnapshot();
    final wasPlaying = playingOrStarting;
    final claimed = ++playRequests;
    // You picked something else meanwhile: that stays, whatever was under way.
    bool ours() => playRequests == claimed;
    await pause();
    if (!ours()) return null;
    // Whatever was on its way is dropped with its generation.
    _loading = false;
    buffering = false;
    await _replaceSession(session, still: ours);
    if (!ours()) return null;
    playing = false;
    lastError = null;
    var opened = false;
    unawaited(play().then((_) => opened = true, onError: (Object _) => opened = true));
    final waited = Stopwatch()..start();
    while (ours() && lastError == null && waited.elapsed < handoffTimeout) {
      // Playing, or paused by you while it opened.
      if (opened && !_loading && !buffering && (playing || !_playWhenLoaded)) return true;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (!ours()) return null;
    // It didn't start: back to what was here.
    ++_generation;
    _stopFallbacks();
    _cancelStreamRequests();
    _loading = false;
    buffering = false;
    playing = false;
    lastError = null;
    if (before != null) {
      await _replaceSession(before, still: ours);
    } else {
      await _stopPlayer();
      if (!ours()) return null;
      _queue.replace([], []);
      _queue.index = -1;
      _needsOpen = true;
      _resumeAt = null;
      position = Duration.zero;
      duration = Duration.zero;
      playingFrom = null;
      playingContext = null;
    }
    if (!ours()) return null;
    notifyListeners();
    if (before != null && wasPlaying) unawaited(play());
    return false;
  }

  /// 0 off, 1 on, 2 smart.
  int get _shuffleState => !shuffle ? 0 : smartShuffle ? 2 : 1;

  @override
  Map<String, dynamic>? nowPlaying() {
    final track = current;
    if (track == null || previewing) return null;
    final song = playKey(track.id, _turn);
    final length = duration > Duration.zero ? duration : track.duration ?? Duration.zero;
    return {
      'title': track.title,
      'song': song,
      'artist': track.artist,
      if (track.isRadio) 'onAir': ?liveTitle,
      'playing': playingOrStarting,
      'positionMs': (_resumeAt ?? position).inMilliseconds,
      'durationMs': length.inMilliseconds,
      // A phone's volume is the system's, not ours.
      if (!Platform.isAndroid && !Platform.isIOS) 'volume': volume,
      // An older Arion sends none of these, and is shown no buttons for them.
      if (!track.isRadio && !track.isPodcast) ...{
        'shuffle': _shuffleState,
        'repeat': repeat.index,
        'liked': user.isLiked(track),
      },
    };
  }

  @override
  Future<bool> remote(String action, num? value, {String? only}) async {
    // Meant for one song: another one picked meanwhile is left alone.
    if (only != null && songKey(sessionSnapshot()) != only) return false;
    switch (action) {
      case 'play':
        unawaited(play());
      case 'pause':
        await pause();
      case 'next':
        unawaited(next());
      case 'previous':
        unawaited(previous());
      case 'seek' when value != null && value >= 0:
        await seek(Duration(milliseconds: value.round()));
      case 'volume' when value != null:
        await setVolume(value.toDouble());
      // With how it was there: pressed twice, or changed here meanwhile, it
      // doesn't go a step too far.
      case 'shuffle' when value == _shuffleState:
        toggleShuffle();
      case 'repeat' when value == repeat.index:
        cycleRepeat();
      case 'like' when value != null:
        if (current case final track? when !track.isRadio && !track.isPodcast && user.isLiked(track) != (value != 0)) user.toggleLike(track);
    }
    return true;
  }

  /// [still]: whether the replacement is wanted once the engine has stopped.
  Future<void> _replaceSession(Map<String, dynamic> session, {bool Function()? still}) async {
    final mine = ++_generation;
    _stopFallbacks();
    _cancelStreamRequests();
    // Whatever was loaded is let go; pressing play opens the new song.
    _needsOpen = true;
    await _stopPlayer();
    // Something else was started meanwhile.
    if (mine != _generation || (still != null && !still())) return;
    _showSession(session);
    _listenedAt = session['at'] as int? ?? _listenedAt;
    _savedQueue = null;
    _lastSavedKey = null;
    _saveSession();
  }

  bool _shutDown = false;

  /// Called when the player learns how long a song is that came without a
  /// length (a pasted link, say), so it can be kept with the song.
  void Function(Track track, Duration duration)? onDurationKnown;

  /// Stops the audio engine for good, before the app quits. Its own thread
  /// keeps reporting changes into Dart; if that is still running when the
  /// process ends, macOS says Arion quit unexpectedly.
  Future<void> shutdown() async {
    if (_shutDown) return;
    _shutDown = true;
    ++_generation;
    ++_smartRun;
    _stopFallbacks();
    _cancelStreamRequests();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    try {
      await _player.stop().timeout(const Duration(seconds: 2));
    } catch (_) {
      // Closing it below ends playback anyway.
    }
    try {
      await _player.dispose().timeout(const Duration(seconds: 3));
    } catch (_) {
      // Quitting must not wait on a player that does not answer.
    }
  }

  @override
  void dispose() {
    _preload?.dispose();
    ++_generation;
    ++_smartRun;
    _stopFallbacks();
    _cancelStreamRequests();
    _sleepTimer?.cancel();
    _sessionTimer?.cancel();
    _sessionSave?.cancel();
    _handover?.cancel();
    _liveTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _position.dispose();
    if (!_shutDown) _player.dispose();
    super.dispose();
  }
}

class _CancelledPlaybackLookup implements Exception {
  const _CancelledPlaybackLookup();
}

/// Plays a list that Recently played doesn't keep, such as an artist's songs,
/// so that its play button can tell it is on.
extension PlayOwned on PlayerService {
  void playOwned(Object owner, void Function() play) {
    final before = queueSerial;
    play();
    if (queueSerial != before) queueOwner = owner;
  }
}
