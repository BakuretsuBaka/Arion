import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_service_mpris/audio_service_mpris.dart' show AudioServiceMpris;
import 'package:audio_session/audio_session.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:smtc_windows/smtc_windows.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import 'app_shutdown.dart';
import 'desktop_window.dart';
import 'song_details.dart';
import 'square_cover.dart';
import 'player.dart';

/// Tells the system what's playing and listens to its controls: the Android
/// notification and lock screen, headphone buttons, the Mac's media keys and
/// Now Playing, Windows' media overlay, Linux's MPRIS (playerctl, KDE, GNOME).
Future<void> startMediaSession(PlayerService player) async {
  try {
    if (Platform.isWindows) {
      await _WindowsMedia.start(player);
    } else {
      // Without this, desktops are told that nothing can be controlled.
      if (Platform.isLinux) {
        AudioServiceMpris.init(
          dBusName: 'arion',
          identity: 'Arion',
          desktopEntry: 'arion',
          canControl: true,
          canPlay: true,
          canPause: true,
          canGoNext: true,
          canGoPrevious: true,
          minimumRate: .5,
          maximumRate: 2,
          onRaiseRequest: () => unawaited(DesktopWindow.show()),
          onQuitRequest: () => unawaited(AppShutdown.quit()),
        );
      }
      await AudioService.init(
        builder: () => ArionAudioHandler(player),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'io.github.bakuretsubaka.arion.playback',
          androidNotificationChannelName: 'Playback',
          androidNotificationIcon: 'mipmap/ic_launcher',
          // Swiping the notification away while paused removes it.
          androidStopForegroundOnPause: true,
          // Android shows it no larger; a huge cover would fill the memory.
          artDownscaleWidth: 1280,
          artDownscaleHeight: 1280,
          fastForwardInterval: PlayerService.episodeSkip,
          rewindInterval: PlayerService.episodeSkip,
        ),
      );
    }
  } catch (e) {
    // Playing still works without system controls.
    // ignore: avoid_print
    print('Media controls unavailable: $e');
  }
}

final _writtenCovers = <String>{};

/// A cover picture for the system: its link, or for local files a small file
/// written once from the embedded picture.
Uri? _artUri(PlayerService player, Track t) {
  final saved = player.cachedArtwork?.call(t);
  if (saved != null) return File(saved).uri;
  final bytes = t.artBytes;
  if (bytes == null || bytes.isEmpty) {
    // Many Mail.ru uploads have no picture; the lists look one up.
    final url = (SongDetails.needsCover(t) ? SongDetails.shared.knownCover(t) : null) ?? t.artUrl;
    return !player.offlineMode && url != null && url.startsWith('http') ? Uri.tryParse(url) : null;
  }
  try {
    // Named after the picture itself, so an edited cover gets a new file
    // and two songs never share one by accident.
    final f = File(p.join(Directory.systemTemp.path, 'arion_cover_${sha256.convert(bytes)}.img'));
    // Written once per picture per run; no disk check on every track change.
    if (!_writtenCovers.contains(f.path)) {
      f.writeAsBytesSync(bytes);
      _writtenCovers.add(f.path);
    }
    return f.uri;
  } catch (_) {
    return null;
  }
}

/// The picture the system can show for [t]: a file or a web address. Square,
/// as in the app: the lock screen shows a video's frame in its full width.
/// Null while one is being cut; the player says when it is there.
Uri? systemArtUri(PlayerService player, Track t) {
  final art = _artUri(player, t);
  // A station's logo would lose its ends.
  if (art == null || t.isRadio) return art;
  return _squares.of(
    art,
    frame: hasVideoFrame(t) || SongDetails.videoFrame('$art'),
    fetch: player.fetchArtwork,
    changed: player.refreshArtwork,
  );
}

final _squares = SquareCovers(Directory.systemTemp);

/// Cuts covers square for the system, each once.
class SquareCovers {
  SquareCovers(this.directory);
  final Directory directory;

  /// What stands for each picture looked at: itself when it is square. Null
  /// while it is being cut.
  final _known = <String, Uri?>{};

  /// [art], or the square cut from it. A video's [frame] that is still online
  /// is saved with [fetch] first: nothing else does while the phone is locked.
  Uri? of(Uri art, {required bool frame, required Future<void> Function(String url)? fetch, required void Function() changed}) {
    final key = '$art';
    if (_known.containsKey(key)) return _known[key];
    if (_known.length > 1000) _known.clear();
    if (!art.isScheme('file')) {
      // Other covers are square, and are looked at once they are saved.
      if (!frame || fetch == null) return art;
      _known[key] = null;
      unawaited(() async {
        try {
          await fetch(key);
        } catch (_) {
          // The system tries by itself then.
        }
        _known[key] = art;
        changed();
      }());
      return null;
    }
    try {
      final bytes = File.fromUri(art).readAsBytesSync();
      if (!notSquare(bytes)) return _known[key] = art;
      _known[key] = null;
      unawaited(() async {
        try {
          final cut = await compute(squareCover, bytes);
          if (cut == null) {
            _known[key] = art;
          } else {
            final file = File(p.join(directory.path, 'arion_square_${sha256.convert(bytes)}.jpg'));
            await file.writeAsBytes(cut);
            _known[key] = file.uri;
          }
        } catch (_) {
          _known[key] = art;
        }
        changed();
      }());
      return null;
    } on FileSystemException {
      return art;
    }
  }
}

class _MediaArtwork {
  Track? _track;
  String? _found;
  bool? _wasOffline;
  int? _coverVersion;
  Uri? _uri;

  Uri? forTrack(PlayerService player, Track? track) {
    // A looked-up cover can arrive after the song started.
    final found = track != null && SongDetails.needsCover(track) ? SongDetails.shared.knownCover(track) : null;
    if (found != _found || !identical(_track, track) || _wasOffline != player.offlineMode || _coverVersion != player.coverVersion) {
      _track = track;
      _found = found;
      _wasOffline = player.offlineMode;
      _coverVersion = player.coverVersion;
      _uri = track == null ? null : systemArtUri(player, track);
    }
    return _uri;
  }
}

class ArionAudioHandler extends BaseAudioHandler with SeekHandler {
  ArionAudioHandler(this.player) {
    player.addListener(_sync);
    player.user.addListener(_sync);
    player.positionListenable.addListener(_syncPosition);
    _sync();
    _watchAudioFocus();
  }

  final PlayerService player;
  Object? _key;
  final _artwork = _MediaArtwork();
  Duration _lastPos = Duration.zero;
  DateTime _lastAt = DateTime.now();
  bool _askedNotifications = false;

  @override
  Future<void> play() => player.play();
  @override
  Future<void> pause() => player.pause();
  @override
  Future<void> stop() => player.pause();
  @override
  Future<void> skipToNext() => player.next();
  @override
  Future<void> skipToPrevious() => player.previous();
  @override
  Future<void> seek(Duration position) => player.seek(position);
  @override
  Future<void> fastForward() => player.skipBy(PlayerService.episodeSkip);
  @override
  Future<void> rewind() => player.skipBy(-PlayerService.episodeSkip);
  @override
  Future<void> onTaskRemoved() => player.pause();

  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    final song = player.current;
    if (name == _backAction) return rewind();
    if (name == _forwardAction) return fastForward();
    if (name == _likeAction && song != null && _canLike(song)) player.user.toggleLike(song);
  }

  static const _likeAction = 'like', _backAction = 'back15', _forwardAction = 'forward15';
  static bool _canLike(Track t) => t.isPlayable && !t.isRadio && !t.isPodcast;

  /// The heart in Android's notification, filled once the song is liked.
  MediaControl? _likeButton(Track? t) {
    if (!Platform.isAndroid || t == null || !_canLike(t)) return null;
    final liked = player.user.isLiked(t);
    return MediaControl.custom(
      androidIcon: liked ? 'drawable/ic_liked' : 'drawable/ic_like',
      label: liked ? tr('Remove from Liked Songs') : tr('Save to Liked Songs'),
      name: _likeAction,
    );
  }

  MediaItem? _item(Track? t, Uri? artwork) {
    if (t == null) return null;
    return MediaItem(
      id: t.id,
      title: t.title,
      artist: t.isRadio ? (player.liveTitle ?? t.artist) : t.artist,
      album: t.isRadio ? t.artist : (t.album == 'Unknown album' ? null : t.shownAlbum),
      duration: t.isRadio ? null : (player.duration > Duration.zero ? player.duration : t.duration),
      artUri: artwork,
    );
  }

  void _sync() {
    final t = player.current;
    final art = _artwork.forTrack(player, t);
    final key = (t?.title, t?.album, t?.artist, art, t?.id, player.duration, player.liveTitle);
    if (key != _key) {
      _key = key;
      mediaItem.add(_item(t, art));
    }
    final liked = Platform.isAndroid && t != null && player.user.isLiked(t);
    final controls = (t?.id, player.playing, player.buffering, player.index, player.clockRate, player.seekRevision, liked);
    if (_controls != controls || _lastDuration != player.duration) {
      _controls = controls;
      _lastDuration = player.duration;
      _publish();
    }
    if (player.playing && !_askedNotifications) {
      _askedNotifications = true;
      _prepareAndroid();
    }
  }

  Object? _controls;
  Duration? _lastDuration;

  void _syncPosition() {
    if (player.current == null || player.buffering) return;
    if (!player.playing) {
      if (_lastPos != player.position) _publish();
      return;
    }
    final elapsed = DateTime.now().difference(_lastAt);
    final expected = _lastPos + elapsed * player.clockRate;
    if ((player.position - expected).abs() > const Duration(milliseconds: 1500)) _publish();
  }

  /// The buttons of the lock screen and the notification. A phone has room for
  /// two beside Play: for an episode those move in it, as in other podcast
  /// players. Newer Androids show only buttons of their own kind there.
  static List<MediaControl> controlsFor(Track? t, {required bool playing, required bool android, required bool ios}) {
    final play = playing ? MediaControl.pause : MediaControl.play;
    if (!(t?.isPodcast ?? false) || !android && !ios) return [MediaControl.skipToPrevious, play, MediaControl.skipToNext];
    if (ios) return [MediaControl.rewind, play, MediaControl.fastForward];
    return [
      MediaControl.custom(androidIcon: 'drawable/ic_back_15', label: tr('Back 15 seconds'), name: _backAction),
      play,
      MediaControl.custom(androidIcon: 'drawable/ic_forward_15', label: tr('Forward 15 seconds'), name: _forwardAction),
    ];
  }

  void _publish() {
    final t = player.current;
    _lastPos = player.position;
    _lastAt = DateTime.now();
    playbackState.add(PlaybackState(
      controls: [
        ...controlsFor(t, playing: player.playing, android: Platform.isAndroid, ios: Platform.isIOS),
        ?_likeButton(t),
      ],
      systemActions: {if (!(t?.isRadio ?? false)) MediaAction.seek},
      androidCompactActionIndices: const [0, 1, 2],
      processingState: t == null
          ? AudioProcessingState.idle
          : (player.buffering && !player.playing ? AudioProcessingState.buffering : AudioProcessingState.ready),
      playing: player.playing,
      updatePosition: player.position,
      speed: player.clockRate,
      queueIndex: player.index,
    ));
  }

  /// Android 13+ asks before showing notifications; ask once, when music starts.
  Future<void> _prepareAndroid() async {
    if (!Platform.isAndroid) return;
    try {
      if (await Permission.notification.isDenied) await Permission.notification.request();
    } catch (e) {
      debugPrint('Could not ask for notification permission: $e');
    }
  }

  /// Pause for calls and other apps' audio, lower the volume for spoken
  /// prompts, pause when headphones are unplugged.
  Future<void> _watchAudioFocus() async {
    if (!(Platform.isAndroid || Platform.isIOS)) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      final focus = AudioFocus(player, request: () => session.setActive(true), unknownIsForGood: Platform.isAndroid);
      session.interruptionEventStream.listen(focus.interrupted);
      session.becomingNoisyEventStream.listen((_) => focus.unplugged());
      player.addListener(focus.sync);
      focus.sync();
    } catch (e) {
      debugPrint('Could not set up audio focus: $e');
    }
  }
}

/// Takes audio focus when music starts and gives way to other apps' audio.
class AudioFocus {
  AudioFocus(this.player, {required this.request, required this.unknownIsForGood});

  final PlayerService player;
  final void Function() request;

  /// Android reports another app taking over for good as an unknown
  /// interruption, and never says that it ended.
  final bool unknownIsForGood;

  bool _resumeAfter = false;
  bool _active = false;

  /// Headphones out: quiet, also once a call that was on is over.
  void unplugged() {
    _resumeAfter = false;
    player.pause();
  }

  /// [PlayerService.pauses] just after giving way: any pause since is yours.
  int _pausesThen = 0;

  void interrupted(AudioInterruptionEvent e) {
    if (!e.begin) {
      player.setDucked(false);
      // iOS reports an end after which nothing should start again as unknown.
      final resume = _resumeAfter && e.type == AudioInterruptionType.pause && player.pauses == _pausesThen;
      _resumeAfter = false;
      resume ? player.play() : sync();
    } else if (e.type == AudioInterruptionType.duck) {
      player.setDucked(true);
    } else if (unknownIsForGood && e.type == AudioInterruptionType.unknown) {
      // Focus is gone: the next play has to ask for it again.
      _resumeAfter = false;
      player.setDucked(false);
      player.pause();
      sync();
    } else if (player.playingOrStarting) {
      _resumeAfter = true;
      player.pause();
      _pausesThen = player.pauses;
    }
  }

  void sync() {
    if (player.playing && !_active) {
      _active = true;
      request();
    } else if (!player.playing && _active && !_resumeAfter) {
      _active = false;
    }
  }
}

/// Windows: the system media overlay (volume flyout, lock screen, media keys).
class _WindowsMedia {
  _WindowsMedia._(this.player);
  final PlayerService player;
  late final SMTCWindows smtc;
  Object? _key;
  final _artwork = _MediaArtwork();

  static Future<void> start(PlayerService player) async {
    await SMTCWindows.initialize();
    final m = _WindowsMedia._(player);
    m.smtc = SMTCWindows(
      metadata: const MusicMetadata(title: 'Arion'),
      timeline: const PlaybackTimeline(startTimeMs: 0, endTimeMs: 1, positionMs: 0, minSeekTimeMs: 0, maxSeekTimeMs: 1),
      config: const SMTCConfig(
        fastForwardEnabled: false,
        nextEnabled: true,
        pauseEnabled: true,
        playEnabled: true,
        rewindEnabled: false,
        prevEnabled: true,
        stopEnabled: false,
      ),
    );
    m.smtc.buttonPressStream.listen((b) {
      switch (b) {
        case PressedButton.play:
          player.play();
        case PressedButton.pause:
          player.pause();
        case PressedButton.next:
          player.next();
        case PressedButton.previous:
          player.previous();
        default:
      }
    });
    player.addListener(m._sync);
    player.positionListenable.addListener(m._syncPosition);
    m._sync();
  }

  Duration _lastPosition = Duration.zero;
  final _timelineClock = Stopwatch();
  Object? _statusKey;

  void _syncPosition() {
    if (player.current == null || player.buffering) return;
    final expected = player.playing ? _lastPosition + _timelineClock.elapsed * player.clockRate : _lastPosition;
    if (!player.playing
        ? player.position != expected
        : _timelineClock.elapsed >= const Duration(seconds: 1) ||
            (player.position - expected).abs() > const Duration(milliseconds: 1500)) {
      _writeTimeline();
    }
  }

  Future<void> _writeTimeline() async {
    final t = player.current;
    if (t == null) return;
    final end = t.isRadio ? 0 : player.duration.inMilliseconds;
    _lastPosition = player.position;
    _timelineClock..reset()..start();
    try {
      await smtc.updateTimeline(PlaybackTimeline(
        startTimeMs: 0,
        endTimeMs: end,
        positionMs: _lastPosition.inMilliseconds,
        minSeekTimeMs: 0,
        maxSeekTimeMs: end,
      ));
    } catch (e) {
      debugPrint('Could not update media controls: $e');
    }
  }

  void _sync() {
    final t = player.current;
    final art = _artwork.forTrack(player, t);
    final key = (t?.id, t?.title, t?.album, t?.artist, art, player.liveTitle);
    final state = (player.playing, t?.id, player.duration, player.clockRate, player.seekRevision);
    if (_statusKey != state) {
      _statusKey = state;
      _writeTimeline();
      smtc.setPlaybackStatus(t == null ? PlaybackStatus.stopped : player.playing ? PlaybackStatus.playing : PlaybackStatus.paused)
          .catchError((Object _) {});
    }
    if (key == _key || t == null) return;
    _key = key;
    smtc.updateMetadata(MusicMetadata(
      title: t.title,
      artist: t.isRadio ? (player.liveTitle ?? t.artist) : t.artist,
      album: t.isRadio || t.album == 'Unknown album' ? '' : t.shownAlbum,
      thumbnail: art?.toString(),
    )).catchError((Object _) {});
  }
}
