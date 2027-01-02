import 'dart:math' show max;
import 'widgets/artist_links.dart';
import 'widgets/skip_icon.dart';
import '../services/lyrics.dart';
import 'widgets/reload.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../services/artwork_cache.dart';
import '../services/library.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../sources/musify.dart';
import '../sources/radio_browser.dart';
import 'devices_sheet.dart';
import 'lyrics_view.dart';
import 'jam_player.dart';
import 'jam_sheet.dart';
import 'widgets/scrolling_line.dart';
import 'widgets/sheet_route.dart';
import 'widgets/sleep_timer.dart';
import 'widgets/artwork.dart';
import 'widgets/explicit_badge.dart';
import 'widgets/playback_position.dart';
import 'widgets/live_badge.dart';
import 'widgets/text_link.dart';
import 'widgets/track_actions.dart';
import '../l10n/tr.dart';
import 'widgets/pointer_popup.dart';
import 'widgets/shuffle_icon.dart';
import 'widgets/play_pause_icon.dart';
import 'widgets/song_slide.dart';

/// An album or artist opened from the player replaces it, so Back goes to
/// where you were before, not into the player again (as in Spotify).
void _leave(BuildContext context, VoidCallback open) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) navigator.pop();
  open();
}

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key});

  static Route<void> route() => SheetRoute(pageBuilder: (_, _, _) => const NowPlayingPage());

  static Route<void>? _open;

  /// Opens the page, once: a second tap while it slides up, a link that starts
  /// a song, or the player bar on a page reached from here would otherwise
  /// stack another copy, and closing would take two goes. A copy further down
  /// is gone back to instead. [route] is for tests.
  static void open(NavigatorState from, {Route<void> Function()? route}) {
    // Its tab can go while a link is looked up.
    if (!from.mounted) return;
    final navigator = Navigator.of(from.context, rootNavigator: true);
    final current = _open;
    if (current != null && current.isActive && current.navigator == navigator) {
      if (!current.isCurrent) navigator.popUntil((r) => r == current);
      return;
    }
    final next = (route ?? NowPlayingPage.route)();
    _open = next;
    navigator.push(next);
  }

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  /// More than the controls take, their occasional extra lines included.
  static const _controlsRoom = 440.0;

  late final _scroll = SheetScrollController(() => mounted ? SheetRoute.of(context) : null);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final t = player.current;
    final scheme = Theme.of(context).colorScheme;
    if (t == null) {
      return Scaffold(appBar: AppBar(), body: Center(child: Text(tr('Nothing playing'))));
    }
    final next = player.firstUpNext;
    // On a phone only the ⋮ menu is at the top right, holding the sleep timer;
    // the queue and lyrics are opened from below.
    final phone = MediaQuery.sizeOf(context).width <= 760;
    final stacked = phone || isPhone;
    final corners = coverCorners(context, 28);
    Widget cover(Track song) => Hero(
      tag: 'artwork',
      flightShuttleBuilder: coverFlight,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: corners,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 40, offset: const Offset(0, 16))],
        ),
        // Tap the cover to open its album, like Spotify.
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: song.isRadio ? null : () => _leave(context, () => openAlbumOf(context, song)),
            onSecondaryTapUp: (d) => showTrackMenuAt(context, song, d.globalPosition, nowPlaying: true),
            child: _LargeCover(key: ValueKey(song.id), track: song),
          ),
        ),
      ),
    );
    // Swipe the cover to go on or back in the queue.
    Widget slidingCover({double? bleed}) => SongSlide(
      song: t,
      index: player.index,
      queue: player.queueSerial,
      previous: player.songBefore,
      next: player.songAfter,
      onNext: player.next,
      onPrevious: () => player.previous(restart: false),
      // The margins on both sides: at rest the covers beside it are just out of view.
      gap: bleed == null ? 48 : bleed * 2,
      bleed: bleed,
      builder: (_, song) => cover(song),
    );

    // On a desktop-wide window with "Keep the player still", the room for a
    // two-line title is always there, so a long title doesn't push the
    // controls down.
    final albumShown = context.select<SettingsService, bool>((s) => s.albumInPlayer);
    final steadyTitle = !(Platform.isAndroid || Platform.isIOS) &&
        MediaQuery.sizeOf(context).width > 760 &&
        context.select<SettingsService, bool>((s) => s.steadyPlayer && s.lyricsEnabled);
    // On a phone a station's genres stand where a song's artist does, its
    // country below: side by side, a long country cuts them off.
    final (credit, country) = phone && t.isRadio ? RadioBrowser.linesOf(t) : (t.artist, null);
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              // Right-click the title for the ⋮ menu.
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition, nowPlaying: true),
                child: _TitleRoom(
                  on: steadyTitle,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PlayerTitle(t.title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  // Artist and album are separate links, like Spotify.
                  Builder(builder: (context) {
                    final style = TextStyle(color: scheme.onSurfaceVariant, fontSize: 16);
                    // A podcast's episodes carry the show as artist and album both;
                    // a self-titled album is shown like any other.
                    final hasAlbum = albumShown && t.album.isNotEmpty && t.album != 'Unknown album' && !t.albumIsPlaceholder && !(t.isPodcast && t.album == t.artist);
                    const badge = Padding(padding: EdgeInsets.only(right: 8), child: ExplicitBadge(size: 16));
                    final artist = t.isPodcast
                        ? TextLink(text: t.artist, style: style, onTap: () => _leave(context, () => openArtistOf(context, t)))
                        : ArtistLinks(
                            artists: credit,
                            style: style,
                            onTap: t.artist == 'Unknown artist' || t.isRadio ? null : (name) => _leave(context, () => openArtistOf(context, t, named: name)),
                          );
                    Widget album(TextStyle style) => ScrollingLine(
                      key: ValueKey(t.id),
                      child: TextLink(text: t.shownAlbum, style: style, onTap: () => _leave(context, () => openAlbumOf(context, t))),
                    );
                    // A phone has no room for both side by side: the album goes below,
                    // and a line that is still too long scrolls.
                    if (stacked) {
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          if (t.explicit) badge,
                          Expanded(child: ScrollingLine(key: ValueKey('${t.id} artist'), child: artist)),
                        ]),
                        if (hasAlbum) Padding(padding: const EdgeInsets.only(top: 2), child: album(style.copyWith(fontSize: 14))),
                      ]);
                    }
                    // The artist stays put; a long album name scrolls in what's left.
                    return LayoutBuilder(builder: (context, box) => Row(children: [
                      if (t.explicit) badge,
                      ConstrainedBox(constraints: BoxConstraints(maxWidth: box.maxWidth * (hasAlbum ? 0.65 : 0.9)), child: artist),
                      if (hasAlbum) ...[Text(' • ', style: style), Expanded(child: album(style))],
                    ]));
                  }),
                ],
              ),
              ),
              ),
            ),
            // On a phone the heart ends where the seek bar's time does.
            Transform.translate(
              offset: Offset(phone ? 12 : 0, 0),
              child: Row(mainAxisSize: MainAxisSize.min, children: [const SuggestionButton(size: 28), LikeButton(track: t, size: 28)]),
            ),
            if (!phone)
              IconButton(tooltip: tr('More'), icon: const Icon(Icons.more_vert_rounded), onPressed: () => showTrackActions(context, t, nowPlaying: true)),
          ],
        ),
        if (country != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextLink(text: country, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
          ),
        // The country takes most of its room from the gap above LIVE.
        SizedBox(height: country == null ? 20 : 8),
        // A station has no length: LIVE and what's on air instead of the seek bar.
        if (t.isRadio)
          Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: LiveStatus(title: player.liveTitle))
        else
          PlaybackSeekBar(key: ValueKey(t.id)),
        const SizedBox(height: 16),
        // Narrow phones (and a podcast's extra buttons) can't fit the row at
        // full size: it shrinks as a whole, staying centred.
        Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: tr('Shuffle'),
                  onPressed: player.toggleShuffle,
                  icon: ShuffleIcon(smart: player.smartShuffle, color: player.shuffle ? scheme.primary : null),
                ),
                const SizedBox(width: 12),
                if (t.isPodcast) ...[
                  IconButton(
                    tooltip: tr('Back 15 seconds'),
                    onPressed: () => player.skipBy(-PlayerService.episodeSkip),
                    icon: const SkipIcon(seconds: 15, forward: false),
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  tooltip: tr('Previous'),
                  iconSize: 40,
                  onPressed: player.previous,
                  icon: const Icon(Icons.skip_previous_rounded),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 72,
                  height: 72,
                  child: Tooltip(
                    message: player.playingOrStarting ? tr('Pause') : tr('Play'),
                    child: FilledButton(
                      style: FilledButton.styleFrom(shape: const CircleBorder(), padding: EdgeInsets.zero),
                      onPressed: player.toggle,
                      child: PlayPauseIcon(playing: player.playing, loading: player.buffering && !player.playing, size: 44, circle: 32, circleColor: scheme.surface),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                IconButton(tooltip: tr('Next'), iconSize: 40, onPressed: player.next, icon: const Icon(Icons.skip_next_rounded)),
                if (t.isPodcast) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: tr('Forward 15 seconds'),
                    onPressed: () => player.skipBy(PlayerService.episodeSkip),
                    icon: const SkipIcon(seconds: 15),
                  ),
                ],
                const SizedBox(width: 12),
                IconButton(
                  tooltip: tr('Repeat'),
                  onPressed: player.cycleRepeat,
                  icon: Icon(
                    player.repeat == LoopMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                    color: player.repeat == LoopMode.off ? null : scheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (!(Platform.isAndroid || Platform.isIOS))
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(children: [
              IconButton(
                tooltip: player.volume == 0 ? tr('Unmute') : tr('Mute'),
                onPressed: player.toggleMute,
                icon: Icon(player.volume == 0
                    ? Icons.volume_off_rounded
                    : player.volume < 50
                        ? Icons.volume_down_rounded
                        : Icons.volume_up_rounded),
              ),
              Expanded(child: Slider(value: player.volume, max: 100, onChanged: player.setVolume)),
            ]),
          ),
        const SizedBox(height: 8),
        // On a phone, Spotify's row of small buttons: devices on the left,
        // share and queue on the right.
        if (phone)
          Row(children: [
            if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)
              Expanded(
                child: Transform.translate(
                  offset: const Offset(-12, 0),
                  child: const Align(alignment: Alignment.centerLeft, child: OutputButton(named: true)),
                ),
              )
            else
              const Spacer(),
            IconButton(
              tooltip: tr('Share'),
              icon: const Icon(Icons.ios_share_rounded),
              onPressed: shareAction(context, t),
            ),
            Transform.translate(
              offset: const Offset(12, 0),
              child: const QueueButton(),
            ),
          ])
        else
          Center(
            child: TextButton.icon(
              onPressed: () => openQueue(context),
              icon: const Icon(Icons.queue_music_rounded),
              // Spaced capitals like "PLAYING FROM"; the title stays as written.
              label: Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: (next == null ? tr('Queue') : tr('Queue • next: {0}', [''])).toUpperCase(),
                    style: const TextStyle(fontSize: 11, letterSpacing: 1.2),
                  ),
                  if (next != null) TextSpan(text: next.title),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        if (player.replacementOrigin case final origin?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tr('Playing from {0} instead', [origin.label]), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ),
        if (player.lastError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(player.lastError!, style: TextStyle(color: scheme.error, fontSize: 12)),
          ),
      ],
    );

    return Reloadable(onReload: () {
      final player = context.read<PlayerService>();
      final song = player.current;
      if (song != null) context.read<LyricsService>().retry(songOfLyrics(player, song)).ignore();
      player.refreshArtwork();
      player.reload();
      // White buttons like Spotify's, not Material's grey.
    }, child: Theme(data: Theme.of(context).copyWith(
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: scheme.onSurface)),
    ), child: _pulledDown(phone: phone, child: Scaffold(
      appBar: AppBar(
        iconTheme: IconThemeData(color: scheme.onSurface),
        actionsIconTheme: IconThemeData(color: scheme.onSurface),
        leading: IconButton(tooltip: tr('Close'), icon: const Icon(Icons.keyboard_arrow_down_rounded), onPressed: () => Navigator.pop(context)),
        // "Playing from Liked Songs", like Spotify.
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
            player.playingFrom == null && !player.playingQueued ? tr('NOW PLAYING') : tr('PLAYING FROM'),
            style: TextStyle(fontSize: 11, letterSpacing: 1.2, color: scheme.onSurfaceVariant),
          ),
          Text(
            player.playingQueued ? tr('Queue') : player.playingFrom ?? t.origin.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
        ]),
        centerTitle: true,
        actions: [
          // On a computer the lyrics card under the player opens them.
          if (!phone && !desktopMenus && context.select<SettingsService, bool>((s) => s.lyricsEnabled))
            IconButton(tooltip: tr('Lyrics'), icon: const Icon(Icons.lyrics_outlined), onPressed: () => openLyrics(context)),
          if (!phone) IconButton(
            tooltip: sleepTimeLeft(player) ?? tr('Sleep timer'),
            icon: Icon(player.sleepActive ? Icons.bedtime_rounded : Icons.bedtime_outlined,
                color: player.sleepActive ? scheme.primary : null),
            onPressed: () => showSleepTimer(context),
          ),
          if (!phone) OutputButton.available ? const OutputButton() : const DevicesButton(),
          if (!phone) IconButton(
            tooltip: tr('Queue'),
            icon: const Icon(Icons.queue_music_rounded),
            onPressed: () => openQueue(context),
          ),
          // The menu starts it; this is there while it runs.
          if (phone && player.sleepActive)
            IconButton(
              tooltip: sleepTimeLeft(player) ?? tr('Sleep timer'),
              icon: Icon(Icons.bedtime_rounded, color: scheme.primary),
              onPressed: () => showSleepTimer(context),
            ),
          if (phone)
            IconButton(tooltip: tr('More'), icon: const Icon(Icons.more_vert_rounded), onPressed: () => showTrackActions(context, t, nowPlaying: true)),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, c) {
          final wide = c.maxWidth > 760;
          if (wide) {
            // Room is kept for the lyrics card whether or not there is one
            // (yet), so the controls above it stay where they are.
            final steady = !(Platform.isAndroid || Platform.isIOS) &&
                context.select<SettingsService, bool>((s) => s.steadyPlayer && s.lyricsEnabled);
            return Padding(
              padding: const EdgeInsets.all(40),
              child: Row(
                children: [
                  Expanded(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: Platform.isAndroid || Platform.isIOS ? slidingCover(bleed: 40) : cover(t)))),
                  const SizedBox(width: 48),
                  Expanded(
                    child: LayoutBuilder(builder: (context, box) {
                      const width = BoxConstraints(maxWidth: 520);
                      // Too short even for the controls: only then it scrolls.
                      if (box.maxHeight < _controlsRoom) {
                        return Center(child: SingleChildScrollView(child: ConstrainedBox(constraints: width, child: controls)));
                      }
                      return Center(
                        child: ConstrainedBox(
                          constraints: width,
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            controls,
                            // The lyrics get what the window has left.
                            Flexible(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 20),
                                child: steady
                                    // Four lines, even ones that wrap, fit in 300.
                                    ? LayoutBuilder(
                                        builder: (context, left) => SizedBox(
                                          height: left.maxHeight.clamp(0, 300),
                                          child: const Align(alignment: Alignment.topCenter, child: LyricsCard(maxLines: 4)),
                                        ),
                                      )
                                    : const LyricsCard(maxLines: 4),
                              ),
                            ),
                          ]),
                        ),
                      );
                    }),
                  ),
                ],
              ),
            );
          }
          // Like Spotify: the player fills the screen; scroll down for the lyrics.
          // Pulled down at the top, the whole player follows.
          return SingleChildScrollView(
              controller: _scroll,
              physics: const ClampingScrollPhysics(),
              child: Column(children: [
                SizedBox(
                  height: c.maxHeight,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                    child: Column(
                      children: [
                        Expanded(child: Center(child: slidingCover())),
                        const SizedBox(height: 28),
                        controls,
                      ],
                    ),
                  ),
                ),
                const LyricsCard(padding: EdgeInsets.fromLTRB(24, 0, 24, 24)),
              ]),
          );
        }),
      ),
    ))));
  }

  /// Swipe down to close, like Spotify's player sheet. On a phone it comes
  /// along with the finger, held by the bar at the top too.
  Widget _pulledDown({required bool phone, required Widget child}) {
    final sheet = phone ? SheetRoute.of(context) : null;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragUpdate: sheet == null ? null : (d) => sheet.pull(d.delta.dy),
      onVerticalDragCancel: sheet == null ? null : () => sheet.letGo(0),
      onVerticalDragEnd: (d) {
        final speed = d.primaryVelocity ?? 0;
        if (sheet != null) {
          sheet.letGo(speed);
        } else if (speed > 400) {
          Navigator.maybePop(context);
        }
      },
      child: child,
    );
  }
}

/// A song's cover as large as it comes.
class _LargeCover extends StatefulWidget {
  const _LargeCover({super.key, required this.track});
  final Track track;

  @override
  State<_LargeCover> createState() => _LargeCoverState();
}

class _LargeCoverState extends State<_LargeCover> {
  (String, String, String, String)? _coverKey;
  Future<String?>? _sharpCover;

  @override
  Widget build(BuildContext context) {
    final t = widget.track;
    final offline = context.select<SettingsService, bool>((s) => s.offlineMode);
    // The picture in the song's file, which the player's copy of it may not
    // carry: that one is there at once.
    final (ownPath, ownBytes) = context.select<LibraryService?, (String?, Uint8List?)>((library) {
      final song = library?.resolveForDisplay(t);
      return (song?.artPath, song?.artBytes);
    });
    final coverKey = !offline && t.origin == TrackOrigin.musify && t.artBytes == null && t.artPath == null && ownPath == null && ownBytes == null
        ? (t.artist, t.title, t.album, MusifySource.covers)
        : null;
    if (coverKey != _coverKey) {
      _coverKey = coverKey;
      _sharpCover = coverKey == null ? null : fetchedCover(MusifySource.largeCover(t), context.read<ArtworkCache?>());
    }
    return FutureBuilder<String?>(
      future: _sharpCover,
      initialData: coverKey == null ? null : MusifySource.knownLargeCover(t),
      // A blank cover for a moment beats a blurry one.
      builder: (context, sharp) => sharp.data == null && sharp.connectionState == ConnectionState.waiting
          ? const Artwork(radius: 28)
          : Artwork(
              track: t,
              bytes: t.artBytes ?? ownBytes,
              url: offline ? t.artUrl : sharp.data ?? t.artUrl,
              radius: 28,
              icon: t.isRadio ? Icons.radio_rounded : Icons.music_note_rounded,
              name: t.isRadio ? t.title : null,
            ),
    );
  }
}

/// Gives the title and artist the room of a two-line title, the extra
/// appearing below them, so what follows doesn't move with the title's length.
class _TitleRoom extends StatelessWidget {
  const _TitleRoom({required this.on, required this.style, required this.child});
  final bool on;
  final TextStyle? style;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!on) return child;
    return Stack(children: [
      ExcludeSemantics(
        child: Opacity(
          opacity: 0,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('\n', maxLines: 2, style: style),
            const SizedBox(height: 4),
            const Text(' ', style: TextStyle(fontSize: 16)),
          ]),
        ),
      ),
      child,
    ]);
  }
}

/// The large player's title, two lines at most. One with a word too long for a
/// line is set a little smaller, so it isn't cut in the middle.
class PlayerTitle extends StatelessWidget {
  const PlayerTitle(this.title, {super.key, this.style});

  final String title;
  final TextStyle? style;

  /// Below this a broken word reads better than small type.
  static const _smallest = 0.75;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final whole = DefaultTextStyle.of(context).style.merge(style);
    final painter = TextPainter(
      text: TextSpan(text: title, style: whole),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    // The widest stretch that has no place to break.
    final word = painter.minIntrinsicWidth;
    painter.dispose();
    final size = whole.fontSize ?? 24;
    // A hair smaller than exact, or rounding breaks it all the same.
    final scale = word > box.maxWidth ? max(_smallest, box.maxWidth / word * 0.98) : 1.0;
    return Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: scale == 1 ? style : whole.copyWith(fontSize: size * scale));
  });
}
