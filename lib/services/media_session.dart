import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:smtc_windows/smtc_windows.dart';

import '../core/track.dart';
import 'player.dart';

/// Tells the system what's playing and listens to its controls: the Android
/// notification and lock screen, headphone buttons, the Mac's media keys and
/// Now Playing, Windows' media overlay, Linux's MPRIS (playerctl, KDE, GNOME).
Future<void> startMediaSession(PlayerService player) async {
  try {
    if (Platform.isWindows) {
      await _WindowsMedia.start(player);
    } else {
      await AudioService.init(
        builder: () => ArionAudioHandler(player),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'io.github.bakuretsubaka.arion.playback',
          androidNotificationChannelName: 'Playback',
          androidNotificationIcon: 'mipmap/ic_launcher',
          // Swiping the notification away while paused removes it.
          androidStopForegroundOnPause: true,
        ),
      );
    }
  } catch (e) {
    // Playing still works without system controls.
    // ignore: avoid_print
    print('Media controls unavailable: $e');
  }
}

/// A cover picture for the system: its link, or for local files a small file
/// written once from the embedded picture.
Uri? _artUri(PlayerService player, Track t) {
  final saved = player.cachedArtwork?.call(t);
  if (saved != null) return File(saved).uri;
  final bytes = t.artBytes;
  if (bytes == null || bytes.isEmpty) {
    final url = t.artUrl;
    return !player.offlineMode && url != null && url.startsWith('http') ? Uri.tryParse(url) : null;
  }
  try {
    final f = File(p.join(Directory.systemTemp.path, 'arion_cover_${t.id.hashCode & 0x7fffffff}.img'));
    if (!f.existsSync()) f.writeAsBytesSync(bytes);
    return f.uri;
  } catch (_) {
    return null;
  }
}

class _MediaArtwork {
  Track? _track;
  bool? _wasOffline;
  int? _coverVersion;
  Uri? _uri;

  Uri? forTrack(PlayerService player, Track? track) {
    if (!identical(_track, track) || _wasOffline != player.offlineMode || _coverVersion != player.coverVersion) {
      _track = track;
      _wasOffline = player.offlineMode;
      _coverVersion = player.coverVersion;
      _uri = track == null ? null : _artUri(player, track);
    }
    return _uri;
  }
}

class ArionAudioHandler extends BaseAudioHandler with SeekHandler {
  ArionAudioHandler(this.player) {
    player.addListener(_sync);
    _sync();
    _watchAudioFocus();
  }

  final PlayerService player;
  String? _key;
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
  Future<void> onTaskRemoved() => player.pause();

  MediaItem? _item(Track? t, Uri? artwork) {
    if (t == null) return null;
    return MediaItem(
      id: t.id,
      title: t.title,
      artist: t.isRadio ? (player.liveTitle ?? t.artist) : t.artist,
      album: t.isRadio ? t.artist : (t.album == 'Unknown album' ? null : t.album),
      duration: t.isRadio ? null : (player.duration > Duration.zero ? player.duration : t.duration),
      artUri: artwork,
    );
  }

  void _sync() {
    final t = player.current;
    final art = _artwork.forTrack(player, t);
    final key = '${t?.title}/${t?.album}/${t?.artist}/$art/${t?.id}/${player.playing}/${player.buffering}/${player.duration.inSeconds}/${player.liveTitle}';
    if (key != _key) {
      _key = key;
      mediaItem.add(_item(t, art));
      _publish();
      if (player.playing && !_askedNotifications) {
        _askedNotifications = true;
        _prepareAndroid();
      }
      return;
    }
    // A seek (or a stall): the position moved off what the system expects.
    if (player.playing) {
      final expected = _lastPos + DateTime.now().difference(_lastAt);
      if ((player.position - expected).abs() > const Duration(milliseconds: 1500)) _publish();
    }
  }

  void _publish() {
    final t = player.current;
    _lastPos = player.position;
    _lastAt = DateTime.now();
    playbackState.add(PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        player.playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: {if (!(t?.isRadio ?? false)) MediaAction.seek},
      androidCompactActionIndices: const [0, 1, 2],
      processingState: t == null
          ? AudioProcessingState.idle
          : (player.buffering && !player.playing ? AudioProcessingState.buffering : AudioProcessingState.ready),
      playing: player.playing,
      updatePosition: player.position,
      speed: 1.0,
      queueIndex: player.index,
    ));
  }

  /// Android 13+ asks before showing notifications; ask once, when music starts.
  Future<void> _prepareAndroid() async {
    if (!Platform.isAndroid) return;
    try {
      if (await Permission.notification.isDenied) await Permission.notification.request();
    } catch (_) {}
  }

  /// Pause for calls and other apps' audio, lower the volume for spoken
  /// prompts, pause when headphones are unplugged.
  Future<void> _watchAudioFocus() async {
    if (!(Platform.isAndroid || Platform.isIOS)) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      var resumeAfter = false;
      session.interruptionEventStream.listen((e) {
        if (e.begin) {
          if (e.type == AudioInterruptionType.duck) {
            player.setDucked(true);
          } else if (player.playing) {
            resumeAfter = true;
            player.pause();
          }
        } else {
          player.setDucked(false);
          if (resumeAfter && e.type != AudioInterruptionType.duck) player.play();
          resumeAfter = false;
        }
      });
      session.becomingNoisyEventStream.listen((_) => player.pause());
      // Take audio focus when music starts.
      var active = false;
      player.addListener(() {
        if (player.playing && !active) {
          active = true;
          session.setActive(true);
        } else if (!player.playing && active && !resumeAfter) {
          active = false;
        }
      });
    } catch (_) {}
  }
}

/// Windows: the system media overlay (volume flyout, lock screen, media keys).
class _WindowsMedia {
  _WindowsMedia._(this.player);
  final PlayerService player;
  late final SMTCWindows smtc;
  String? _key;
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
    m._sync();
  }

  void _sync() {
    final t = player.current;
    final art = _artwork.forTrack(player, t);
    final key = '${t?.title}/${t?.album}/${t?.artist}/$art/${t?.id}/${player.playing}/${player.duration.inSeconds}/${player.liveTitle}';
    if (key == _key) return;
    _key = key;
    () async {
      try {
        if (t == null) {
          await smtc.setPlaybackStatus(PlaybackStatus.stopped);
          return;
        }
        await smtc.updateMetadata(MusicMetadata(
          title: t.title,
          artist: t.isRadio ? (player.liveTitle ?? t.artist) : t.artist,
          album: t.isRadio || t.album == 'Unknown album' ? '' : t.album,
          thumbnail: art?.toString(),
        ));
        final end = player.duration.inMilliseconds;
        await smtc.updateTimeline(PlaybackTimeline(
          startTimeMs: 0,
          endTimeMs: t.isRadio ? 0 : end,
          positionMs: player.position.inMilliseconds,
          minSeekTimeMs: 0,
          maxSeekTimeMs: t.isRadio ? 0 : end,
        ));
        await smtc.setPlaybackStatus(player.playing ? PlaybackStatus.playing : PlaybackStatus.paused);
      } catch (_) {}
    }();
  }
}
