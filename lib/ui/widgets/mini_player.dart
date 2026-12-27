import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/desktop_window.dart';
import '../../services/jam.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../jam_page.dart';
import '../devices_sheet.dart';
import '../lyrics_view.dart';
import '../now_playing.dart';
import '../queue_page.dart';
import 'artwork.dart';
import 'playback_position.dart';
import 'swipe_song.dart';
import 'live_badge.dart';
import 'artist_links.dart';
import 'text_link.dart';
import 'track_actions.dart';
import '../../l10n/tr.dart';
import 'shuffle_icon.dart';

/// The player shown under every page: a compact bar on phones and a full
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
        wide ? (p.volume, p.shuffle, p.smartShuffle, p.canSmartShuffle, p.repeat) : null,
      );
    });
    final t = player.current;
    if (t == null) return const SizedBox.shrink();
    if (wide) return _PlayerBar(player: player, track: t);
    return SafeArea(top: false, bottom: !aboveNavBar, child: _PhoneMiniPlayer(player: player, track: t));
  }
}

/// A guest's player: what the host is playing and the next button, in place
/// of the bar for your own songs. The sound comes from the host's device.
class _JamBar extends StatelessWidget {
  const _JamBar({required this.wide});
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    final now = jam.nowPlaying;
    final row = Row(children: [
      if (now != null) Artwork(url: now.artUrl, size: wide ? 56 : 42, radius: 6) else Icon(Icons.groups_rounded, size: wide ? 40 : 30, color: scheme.primary),
      const SizedBox(width: 12),
      Expanded(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            now == null ? tr('Jam') : '${tr('Jam')} · ${jam.playing ? tr('Now playing') : tr('Paused')}',
            style: TextStyle(color: scheme.primary, fontSize: 12, fontWeight: FontWeight.w600),
          ),
          Text(
            now?.title ?? tr('Nothing is playing. Add a song!'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (now != null) Text(now.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
        ]),
      ),
      if (now != null && jam.hostAllowsControl) IconButton(tooltip: tr('Next'), onPressed: jam.skip, icon: const Icon(Icons.skip_next_rounded)),
    ]);
    void open() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const JamPage()));
    if (wide) {
      return Material(
        color: scheme.surfaceContainerLow,
        child: InkWell(
          onTap: open,
          child: Container(
            height: 84,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)))),
            child: row,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: open, child: Padding(padding: const EdgeInsets.fromLTRB(8, 8, 4, 8), child: row)),
      ),
    );
  }
}

void _openNowPlaying(BuildContext context) => NowPlayingPage.open(Navigator.of(context));
void _openQueue(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QueuePage()));

Widget _playPauseIcon(PlayerService p, {double size = 30, Color? color}) => p.buffering && !p.playing
    ? SizedBox(width: size * 0.8, height: size * 0.8, child: CircularProgressIndicator(strokeWidth: 2.5, color: color))
    : Icon(p.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: size, color: color);

/// Phone: art, title, like, play/pause. Swipe left/right to skip, tap to open.
class _PhoneMiniPlayer extends StatelessWidget {
  const _PhoneMiniPlayer({required this.player, required this.track});
  final PlayerService player;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final t = track;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openNowPlaying(context),
          onLongPress: () => showTrackActions(context, t, nowPlaying: true),
          onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition, nowPlaying: true),
          child: GestureDetector(
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) < -300) _openNowPlaying(context);
            },
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 4, 6),
                child: Row(children: [
                  Expanded(
                    // Like Spotify: swipe the song left for the next one,
                    // right for the one before.
                    child: SwipeSong(
                      clip: true,
                      onNext: player.next,
                      onPrevious: () => player.previous(restart: false),
                      child: Row(children: [
                    Hero(
                        tag: 'artwork',
                        child: Artwork(
                            track: t,
                    bytes: t.artBytes,
                            url: t.artUrl,
                            size: 42,
                            radius: 6,
                            icon: t.isRadio ? Icons.radio_rounded : Icons.music_note_rounded,
                  name: t.isRadio ? t.title : null)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        // Keep the title left-aligned (the default centers it).
                        layoutBuilder: (current, previous) =>
                            Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
                        child: Column(
                          key: ValueKey(t.id),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(t.title,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text(t.isRadio ? (player.liveTitle ?? t.artist) : t.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                          ],
                        ),
                      ),
                    ),
                      ]),
                    ),
                  ),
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
          ),
        ),
      ),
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
      if (t.isPlayable) LikeButton(track: t, size: 20),
    ]),
    );

    final controls = Column(mainAxisSize: MainAxisSize.min, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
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

    final extras = Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      IconButton(
          tooltip: tr('Mini player'), iconSize: 20, onPressed: DesktopWindow.enterMini, icon: const Icon(Icons.picture_in_picture_alt_rounded)),
      if (context.select<SettingsService, bool>((s) => s.lyricsEnabled))
        IconButton(tooltip: tr('Lyrics'), iconSize: 20, onPressed: () => openLyrics(context), icon: const Icon(Icons.lyrics_outlined)),
      IconButton(tooltip: tr('Queue'), iconSize: 20, onPressed: () => _openQueue(context), icon: const Icon(Icons.queue_music_rounded)),
      const DevicesButton(iconSize: 20),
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
      SizedBox(
        width: 110,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: SliderComponentShape.noOverlay,
          ),
          child: Slider(value: player.volume, max: 100, onChanged: player.setVolume),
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
