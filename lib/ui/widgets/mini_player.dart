import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/desktop_window.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../lyrics_view.dart';
import '../now_playing.dart';
import '../queue_page.dart';
import 'artwork.dart';
import 'live_badge.dart';
import 'text_link.dart';
import 'track_actions.dart';
import '../../l10n/tr.dart';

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
    final player = context.watch<PlayerService>();
    final t = player.current;
    if (t == null) return const SizedBox.shrink();
    if (MediaQuery.sizeOf(context).width >= wideBreakpoint) return _PlayerBar(player: player, track: t);
    return SafeArea(top: false, bottom: !aboveNavBar, child: _PhoneMiniPlayer(player: player, track: t));
  }
}

void _openNowPlaying(BuildContext context) => Navigator.of(context).push(NowPlayingPage.route());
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
    final total = player.duration.inMilliseconds;
    final progress = total == 0 ? 0.0 : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openNowPlaying(context),
          onLongPress: () => showTrackActions(context, t),
          onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition),
          child: GestureDetector(
            // Like Spotify: swipe the bar left for the next song, right for the previous one.
            onHorizontalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v < -300) player.next();
              if (v > 300) player.previous();
            },
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) < -300) _openNowPlaying(context);
            },
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 4, 6),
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
                  if (t.isPlayable) LikeButton(track: t),
                  IconButton(
                    tooltip: player.playing ? tr('Pause') : tr('Play'),
                    onPressed: player.toggle,
                    icon: _playPauseIcon(player),
                  ),
                ]),
              ),
              LinearProgressIndicator(
                value: t.isRadio ? 0 : progress,
                minHeight: 2,
                backgroundColor: scheme.onSurface.withValues(alpha: 0.12),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Wide windows: song on the left, controls + seek bar in the middle,
/// queue and volume on the right — the layout Spotify uses on desktop.
class _PlayerBar extends StatefulWidget {
  const _PlayerBar({required this.player, required this.track});
  final PlayerService player;
  final Track track;

  @override
  State<_PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<_PlayerBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final t = widget.track;
    final scheme = Theme.of(context).colorScheme;
    final total = player.duration.inMilliseconds.toDouble();
    final pos = _drag ?? player.position.inMilliseconds.toDouble().clamp(0.0, total == 0 ? 1.0 : total);
    final small = TextStyle(color: scheme.onSurfaceVariant, fontSize: 11, fontFeatures: const [FontFeature.tabularFigures()]);

    // Right-click the song for the same menu as ⋯ on song rows.
    final song = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition),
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
          TextLink(
            text: t.artist,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            onTap: t.artist == 'Unknown artist' || t.isRadio ? null : () => openArtistOf(context, t),
          ),
        ]),
      ),
      if (t.isPlayable) LikeButton(track: t, size: 20),
    ]),
    );

    final controls = Column(mainAxisSize: MainAxisSize.min, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: player.shuffle ? tr('Disable shuffle') : tr('Enable shuffle'),
          iconSize: 20,
          onPressed: player.toggleShuffle,
          icon: Icon(Icons.shuffle_rounded, color: player.shuffle ? scheme.primary : scheme.onSurfaceVariant),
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
            LoopMode.off => 'Enable repeat',
            LoopMode.all => 'Enable repeat one',
            LoopMode.one => 'Disable repeat',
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
      Row(children: [
        SizedBox(width: 40, child: Text(formatDuration(Duration(milliseconds: pos.round())), style: small, textAlign: TextAlign.right)),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: SliderComponentShape.noOverlay,
            ),
            child: Slider(
              value: pos,
              max: total == 0 ? 1 : total,
              onChanged: total == 0 ? null : (v) => setState(() => _drag = v),
              onChangeEnd: (v) {
                player.seek(Duration(milliseconds: v.round()));
                setState(() => _drag = null);
              },
            ),
          ),
        ),
        SizedBox(width: 40, child: Text(formatDuration(player.duration), style: small)),
      ]),
    ]);

    final extras = Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      IconButton(
          tooltip: tr('Mini player'), iconSize: 20, onPressed: DesktopWindow.enterMini, icon: const Icon(Icons.picture_in_picture_alt_rounded)),
      if (context.select<SettingsService, bool>((s) => s.lyricsEnabled))
        IconButton(tooltip: tr('Lyrics'), iconSize: 20, onPressed: () => openLyrics(context), icon: const Icon(Icons.lyrics_outlined)),
      IconButton(tooltip: tr('Queue'), iconSize: 20, onPressed: () => _openQueue(context), icon: const Icon(Icons.queue_music_rounded)),
      IconButton(
        tooltip: player.volume == 0 ? tr('Unmute') : tr('Mute'),
        iconSize: 20,
        onPressed: () => player.setVolume(player.volume == 0 ? 100 : 0),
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
