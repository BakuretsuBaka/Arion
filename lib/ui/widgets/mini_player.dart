import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/desktop_window.dart';
import '../../services/jam.dart';
import '../../services/network_status.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../jam_player.dart';
import '../jam_sheet.dart';
import '../devices_sheet.dart';
import '../lyrics_view.dart';
import '../now_playing.dart';
import 'jam_parts.dart';
import 'artwork.dart';
import 'playback_position.dart';
import 'play_pause_icon.dart';
import 'song_slide.dart';
import 'live_badge.dart';
import 'artist_links.dart';
import 'text_link.dart';
import 'track_actions.dart';
import '../../l10n/tr.dart';
import 'skip_icon.dart';
import 'shuffle_icon.dart';
import 'tab_shell.dart';

/// The player shown under every page: a compact bar on phones and a full
class _NetworkLine extends StatelessWidget {
  const _NetworkLine({required this.icon, required this.text, required this.action, required this.onPressed, required this.onClose});
  final IconData icon;
  final String text, action;
  final VoidCallback onPressed, onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 4, 0),
      child: Row(children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13))),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .5),
          child: TextButton(onPressed: onPressed, child: Text(action, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ),
        IconButton(tooltip: tr('Close'), iconSize: 18, color: scheme.onSurfaceVariant, icon: const Icon(Icons.close_rounded), onPressed: onClose),
      ]),
    );
  }
}

/// Spotify-desktop style bar (controls, seek bar, volume, queue) on wide windows.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, this.aboveNavBar = false});

  /// True when the tab bar sits below it (Home): the tab bar already keeps
  /// clear of the system navigation bar. Everywhere else the mini player is
  /// the bottom-most bar and must leave room for Android's buttons itself.
  final bool aboveNavBar;

  static const wideBreakpoint = 840.0;

  @override
  Widget build(BuildContext context) {
    // The tabs' own is below.
    if (TabShell.holds(context)) return const SizedBox.shrink();
    final bar = _bar(context);
    final line = _networkLine(context);
    if (line == null) return bar ?? const SizedBox.shrink();
    if (bar == null) return SafeArea(top: false, bottom: !aboveNavBar, child: line);
    return Column(mainAxisSize: MainAxisSize.min, children: [line, bar]);
  }

  /// "No internet" above the player, on every page that has it.
  Widget? _networkLine(BuildContext context) {
    final network = context.watch<NetworkStatus?>();
    if (network == null) return null;
    final offlineMode = context.select<SettingsService, bool>((s) => s.offlineMode);
    final settings = context.read<SettingsService>();
    if (network.offline && !offlineMode && !network.closed) {
      return _NetworkLine(
        onClose: network.close,
        icon: Icons.cloud_off_rounded,
        text: tr('No internet'),
        action: tr('Offline mode'),
        onPressed: () {
          network.choseOfflineMode = true;
          settings.offlineMode = true;
        },
      );
    }
    if (!network.offline && offlineMode && network.choseOfflineMode) {
      return _NetworkLine(
        onClose: network.close,
        icon: Icons.cloud_done_outlined,
        text: tr('You’re online again'),
        action: tr('Turn off Offline mode'),
        onPressed: () => settings.offlineMode = false,
      );
    }
    return null;
  }

  Widget? _bar(BuildContext context) {
    final player = context.read<PlayerService>();
    final wide = MediaQuery.sizeOf(context).width >= wideBreakpoint;
    // In someone's Jam the player is the Jam's, until you play something
    // of your own.
    final inJam = context.select<JamService?, bool>((j) => j?.role == JamRole.guest) && !context.select((PlayerService p) => p.playing);
    if (inJam) {
      return wide
          ? const SafeArea(top: false, child: _JamBar(wide: true))
          : SafeArea(top: false, bottom: !aboveNavBar, child: const _JamBar(wide: false));
    }
    context.select((PlayerService p) {
      final current = p.current;
      if (current == null) return null;
      return (
        identityHashCode(current), p.playing, p.buffering, p.liveTitle,
        // On a phone, the songs a swipe brings in.
        wide ? (p.volume, p.shuffle, p.smartShuffle, p.canSmartShuffle, p.repeat) : (p.index, identityHashCode(p.songBefore), identityHashCode(p.songAfter)),
      );
    });
    final t = player.current;
    if (t == null) {
      // A Jam without a song yet still shows who is there.
      if (!_jamOn(context)) return null;
      return SafeArea(
        top: false,
        bottom: wide || !aboveNavBar,
        child: wide
            ? const JamStrip()
            : Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 4), child: ClipRRect(borderRadius: BorderRadius.circular(12), child: const JamStrip())),
      );
    }
    if (wide) return _WithJam(child: _PlayerBar(player: player, track: t));
    return SafeArea(top: false, bottom: !aboveNavBar, child: _PhoneMiniPlayer(player: player, track: t));
  }
}

/// A guest's player: what the host is playing, in place of the bar for your
/// own songs and used like it. The sound comes from the host's device.
class _JamBar extends StatelessWidget {
  const _JamBar({required this.wide});
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    final now = jam.nowPlaying;
    final row = Row(children: [
      if (now != null) Artwork(track: now.track, url: now.artUrl, size: wide ? 56 : 42, radius: 6) else Icon(Icons.groups_rounded, size: wide ? 40 : 30, color: scheme.primary),
      SizedBox(width: wide ? 12 : 10),
      Expanded(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            now?.title ?? tr('Nothing is playing. Add a song!'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (now != null) Text(jam.onAir ?? now.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
        ]),
      ),
      if (now != null) ...[
        if (!wide)
          IconButton(
            tooltip: tr('Listen on this device'),
            iconSize: 22,
            onPressed: () => listenToJamHere(context, !jam.listenHere),
            icon: Icon(jam.listenHere ? Icons.headphones_rounded : Icons.headphones_outlined, color: jam.listenHere ? scheme.primary : null),
          ),
        JamHeart(now),
        if (jam.canControl)
          IconButton(
            tooltip: jam.playing ? tr('Pause') : tr('Play'),
            onPressed: jam.toggle,
            icon: Icon(jam.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 30),
          ),
        // On a phone the large player has it, as for your own songs.
        if (jam.hostAllowsControl && (wide || !jam.canControl)) IconButton(tooltip: tr('Next'), onPressed: jam.skip, icon: const Icon(Icons.skip_next_rounded)),
      ],
    ]);
    void open() => JamPlayerPage.open(Navigator.of(context));
    final length = now?.durationMs ?? 0;
    final progress = JamPosition(
      builder: (_, position) => LinearProgressIndicator(
        value: length <= 0 ? 0 : (position.inMilliseconds / length).clamp(0, 1),
        minHeight: 2,
        backgroundColor: scheme.onSurface.withValues(alpha: .12),
      ),
    );
    if (wide) {
      return Material(
        color: scheme.surfaceContainerLow,
        child: InkWell(
          onTap: open,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            progress,
            Container(height: 84, padding: const EdgeInsets.symmetric(horizontal: 12), child: row),
          ]),
        ),
      );
    }
    return _PhoneCard(
      onTap: open,
      onSwipeUp: open,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: _phonePadding, child: row),
        progress,
      ]),
    );
  }
}

const _phonePadding = EdgeInsets.fromLTRB(8, 8, 4, 8);

/// The small player's card on a phone, with the Jam's line on top while one
/// is on.
class _PhoneCard extends StatelessWidget {
  const _PhoneCard({required this.onTap, required this.onSwipeUp, required this.child, this.onLongPress, this.onSecondaryTapUp});
  final VoidCallback onTap, onSwipeUp;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_jamOn(context)) const JamStrip(),
            InkWell(
              onTap: onTap,
              onLongPress: onLongPress,
              onSecondaryTapUp: onSecondaryTapUp,
              child: GestureDetector(
                onVerticalDragEnd: (d) {
                  if ((d.primaryVelocity ?? 0) < -300) onSwipeUp();
                },
                // The buttons are no taller than the cover: they would make the
                // whole card taller.
                child: IconButtonTheme(
                  data: IconButtonThemeData(
                    style: IconButton.styleFrom(minimumSize: const Size(40, 40), maximumSize: const Size(44, 42), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  ),
                  child: child,
                ),
              ),
            ),
          ]),
        ),
      );
}

bool _jamOn(BuildContext context) => context.select<JamService?, bool>((jam) => jam?.active ?? false);

/// A wide window's bar, below the Jam's line while one is on.
class _WithJam extends StatelessWidget {
  const _WithJam({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => _jamOn(context) ? Column(mainAxisSize: MainAxisSize.min, children: [const JamStrip(), child]) : child;
}

void _openNowPlaying(BuildContext context) => NowPlayingPage.open(Navigator.of(context));

Widget _playPauseIcon(PlayerService p, {double size = 30, Color? color}) =>
    PlayPauseIcon(playing: p.playing, loading: p.buffering && !p.playing, size: size, color: color);

/// Phone: art, title, like, play/pause. Swipe left/right to skip, tap to open.
class _PhoneMiniPlayer extends StatelessWidget {
  const _PhoneMiniPlayer({required this.player, required this.track});
  final PlayerService player;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final t = track;
    final scheme = Theme.of(context).colorScheme;
    return _PhoneCard(
          onTap: () => _openNowPlaying(context),
          onSwipeUp: () => _openNowPlaying(context),
          onLongPress: () => showTrackActions(context, t, nowPlaying: true),
          onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition, nowPlaying: true),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: _phonePadding,
                child: Row(children: [
                  Expanded(
                    // Like Spotify: swipe the song left for the next one,
                    // right for the one before.
                    child: SongSlide(
                      bleed: 0,
                      softEdge: 12,
                      song: t,
                      index: player.index,
                      queue: player.queueSerial,
                      previous: player.songBefore,
                      next: player.songAfter,
                      onNext: player.next,
                      onPrevious: () => player.previous(restart: false),
                      builder: (context, t) => Row(children: [
                        Hero(
                          tag: 'artwork',
                          child: Artwork(
                            track: t,
                            bytes: t.artBytes,
                            url: t.artUrl,
                            size: 42,
                            radius: 6,
                            icon: t.isRadio ? Icons.radio_rounded : Icons.music_note_rounded,
                            name: t.isRadio ? t.title : null,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(t.title,
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                              Text(t.isRadio && t.id == track.id ? (player.liveTitle ?? t.artist) : t.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                            ],
                          ),
                        ),
                      ]),
                    ),
                  ),
                  if (OutputButton.available) const OutputButton(iconSize: 22),
                  const SuggestionButton(),
                  if (t.isPlayable) LikeButton(track: t),
                  IconButton(
                    tooltip: player.playing ? tr('Pause') : tr('Play'),
                    onPressed: player.toggle,
                    icon: _playPauseIcon(player),
                  ),
                ]),
              ),
              if (t.isRadio)
                LinearProgressIndicator(value: 0, minHeight: 2, backgroundColor: scheme.onSurface.withValues(alpha: 0.12))
              else
                PlaybackProgressBar(height: 2, backgroundColor: scheme.onSurface.withValues(alpha: 0.12)),
            ]),
    );
  }
}

/// Wide windows: song on the left, controls + seek bar in the middle,
/// queue and volume on the right — the layout Spotify uses on desktop.
class _PlayerBar extends StatelessWidget {
  const _PlayerBar({required this.player, required this.track});
  final PlayerService player;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final t = track;
    final scheme = Theme.of(context).colorScheme;

    // Right-click the song for the same menu as ⋯ on song rows.
    final song = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition, nowPlaying: true),
      child: Row(children: [
      GestureDetector(
        onTap: () => _openNowPlaying(context),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Hero(
              tag: 'artwork',
              child: Artwork(
                  track: t,
                  bytes: t.artBytes,
                  url: t.artUrl,
                  size: 56,
                  radius: 6,
                  icon: t.isRadio ? Icons.radio_rounded : Icons.music_note_rounded,
                name: t.isRadio ? t.title : null)),
        ),
      ),
      const SizedBox(width: 12),
      Flexible(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextLink(
            text: t.title,
            style: const TextStyle(fontWeight: FontWeight.w600),
            onTap: () => _openNowPlaying(context),
          ),
          if (t.isPodcast)
            TextLink(text: t.artist, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12), onTap: () => openArtistOf(context, t))
          else
            ArtistLinks(
              artists: t.artist,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              onTap: t.artist == 'Unknown artist' || t.isRadio ? null : (name) => openArtistOf(context, t, named: name),
            ),
        ]),
      ),
      const SuggestionButton(size: 20),
      if (t.isPlayable) LikeButton(track: t, size: 20),
    ]),
    );

    final controls = Column(mainAxisSize: MainAxisSize.min, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        // An episode is moved through, not shuffled or repeated.
        if (t.isPodcast)
          IconButton(
            tooltip: tr('Back 15 seconds'),
            onPressed: () => player.skipBy(-PlayerService.episodeSkip),
            icon: const SkipIcon(seconds: 15, forward: false),
          )
        else
          IconButton(
            tooltip: !player.shuffle
                ? tr('Enable shuffle')
                : !player.smartShuffle && player.canSmartShuffle ? tr('Enable smart shuffle') : tr('Disable shuffle'),
            iconSize: 20,
            onPressed: player.toggleShuffle,
            icon: ShuffleIcon(smart: player.smartShuffle, color: player.shuffle ? scheme.primary : scheme.onSurfaceVariant),
          ),
        IconButton(tooltip: tr('Previous'), onPressed: player.previous, icon: const Icon(Icons.skip_previous_rounded)),
        const SizedBox(width: 4),
        SizedBox(
          width: 36,
          height: 36,
          child: IconButton.filled(
            tooltip: player.playing ? tr('Pause') : tr('Play'),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(backgroundColor: scheme.onSurface, foregroundColor: scheme.surface),
            onPressed: player.toggle,
            icon: _playPauseIcon(player, size: 24, color: scheme.surface),
          ),
        ),
        const SizedBox(width: 4),
        IconButton(tooltip: tr('Next'), onPressed: player.next, icon: const Icon(Icons.skip_next_rounded)),
        if (t.isPodcast)
          IconButton(
            tooltip: tr('Forward 15 seconds'),
            onPressed: () => player.skipBy(PlayerService.episodeSkip),
            icon: const SkipIcon(seconds: 15),
          )
        else
          IconButton(
            tooltip: switch (player.repeat) {
              LoopMode.off => tr('Enable repeat'),
              LoopMode.all => tr('Enable repeat one'),
              LoopMode.one => tr('Disable repeat'),
            },
            iconSize: 20,
            onPressed: player.cycleRepeat,
            icon: Icon(
              player.repeat == LoopMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
              color: player.repeat == LoopMode.off ? scheme.onSurfaceVariant : scheme.primary,
            ),
          ),
      ]),
      if (t.isRadio)
        Padding(padding: const EdgeInsets.only(top: 6), child: LiveStatus(title: player.liveTitle, small: true))
      else
        PlaybackSeekBar(key: ValueKey(t.id), compact: true, bottomBar: true),
    ]);

    // A tablet has no small window to turn into.
    final tablet = OutputButton.available;
    final extras = Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      if (!tablet) IconButton(
          tooltip: tr('Mini player'), iconSize: 20, onPressed: DesktopWindow.enterMini, icon: const Icon(Icons.picture_in_picture_alt_rounded)),
      if (context.select<SettingsService, bool>((s) => s.lyricsEnabled))
        IconButton(tooltip: tr('Lyrics'), iconSize: 20, onPressed: () => openLyrics(context), icon: const Icon(Icons.lyrics_outlined)),
      IconButton(tooltip: tr('Queue'), iconSize: 20, onPressed: () => openQueue(context), icon: const Icon(Icons.queue_music_rounded)),
      tablet ? const OutputButton(iconSize: 20) : const DevicesButton(iconSize: 20),
      IconButton(
        tooltip: player.volume == 0 ? tr('Unmute') : tr('Mute'),
        iconSize: 20,
        onPressed: player.toggleMute,
        icon: Icon(player.volume == 0
            ? Icons.volume_off_rounded
            : player.volume < 50
                ? Icons.volume_down_rounded
                : Icons.volume_up_rounded),
      ),
      // Shorter where the buttons need the room.
      Flexible(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 110),
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: SliderComponentShape.noOverlay,
            ),
            child: Slider(value: player.volume, max: 100, onChanged: player.setVolume),
          ),
        ),
      ),
      IconButton(
        tooltip: tr('Now playing view'),
        iconSize: 20,
        onPressed: () => _openNowPlaying(context),
        icon: const Icon(Icons.open_in_full_rounded),
      ),
    ]);

    return Material(
      color: scheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Container(
          height: 84,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)))),
          child: Row(children: [
            Expanded(flex: 3, child: song),
            Expanded(flex: 4, child: controls),
            Expanded(flex: 3, child: extras),
          ]),
        ),
      ),
    );
  }
}

/// Text that underlines on hover and opens something on click (desktop).
