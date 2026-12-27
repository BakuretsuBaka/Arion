import '../../core/play_counts.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../services/settings.dart';
import '../../sources/source.dart';
import '../../sources/musify.dart';
import '../../core/track.dart';
import '../../services/downloads.dart';
import '../../services/library.dart';
import '../../services/player.dart';
import '../../services/user_library.dart';
import 'artist_links.dart';
import 'artwork.dart';
import 'explicit_badge.dart';
import 'song_selection.dart';
import 'text_link.dart';
import 'track_actions.dart';
import 'track_table.dart';
import '../../l10n/tr.dart';

class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.track,
    this.onTap,
    this.trailing,
    this.action,
    this.playlist,
    this.showLike = true,
    this.swipeToQueue = true,
    this.showAlbum = true,
    this.columns,
    this.inPlaceOfLike,
  });

  final Track track;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// A button of the list's own, before the heart and the menu.
  final Widget? action;
  final Playlist? playlist;
  final bool showLike;

  /// Swipe right to add to the queue, like Spotify (off inside the queue itself).
  final bool swipeToQueue;

  /// Album name in the second line (off on an album's own page).
  final bool showAlbum;

  /// Shown where the like button goes (the queue's current song).
  final Widget? inPlaceOfLike;

  /// Set on wide windows to lay the row out as a table.
  final TrackColumns? columns;

  /// "Artist • Album • Source"; the album is left out when unknown or when
  /// it's just the song's title (singles).
  static String subtitleFor(Track t, {bool showAlbum = true}) {
    final album = t.shownAlbum.trim();
    final useful =
        showAlbum &&
        album.isNotEmpty &&
        album != 'Unknown album' &&
        album.toLowerCase() != t.title.trim().toLowerCase();
    return [
      t.artist,
      if (useful) album,
      if (!t.isLocal) t.origin.label,
    ].join(' • ');
  }

  static (Track, Object) _snapshot(Track track) => (
    track,
    (
      track.title,
      track.artist,
      track.shownAlbum,
      track.uri,
      track.path,
      track.artUrl,
      track.artPath,
      track.artBytes,
    ),
  );

  /// The row number in front of the cover.
  Widget _numbered(BuildContext context, Widget cover) {
    final c = columns;
    if (c == null) return cover;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: TrackColumns.numberWidth,
          child: Text('${c.number}', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        cover,
      ],
    );
  }

  /// Title over artist, and as a table also the album and when it was added.
  Widget _spread(BuildContext context, Track track, Widget title, Widget artist) {
    final c = columns;
    final named = DefaultTextStyle.merge(
      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
      child: artist,
    );
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [title, named],
    );
    if (c == null) return left;
    final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
    Widget cell(String text, int flex, {VoidCallback? onTap}) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        // Only the words are the link; the rest of the cell plays the song.
        child: Align(alignment: AlignmentDirectional.centerStart, child: TextLink(text: text, style: muted, onTap: onTap)),
      ),
    );
    final album = (track.albumIsPlaceholder || track.album == 'Unknown album') ? '' : track.shownAlbum;
    return Row(
      children: [
        Expanded(
          flex: TrackColumns.titleFlex,
          child: Padding(padding: const EdgeInsets.only(right: 12), child: left),
        ),
        if (c.album) cell(album, TrackColumns.albumFlex, onTap: album.isEmpty ? null : () => openAlbumOf(context, track)),
        if (c.dates) cell(c.added == null ? '' : addedAgo(context, c.added!), TrackColumns.addedFlex),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // A Musify list names no album: the row asks for the real one.
    final musify = track.albumIsPlaceholder
        ? context.read<List<OnlineSource>?>()?.whereType<MusifySource>().firstOrNull
        : null;
    // Greyed out: an artist you chose not to hear.
    final blocked = context.select((UserLibrary? user) => user?.blocks(track) ?? false);
    Widget dimmed(Widget row) => blocked ? Opacity(opacity: 0.4, child: row) : row;
    if (musify == null || context.read<SettingsService?>()?.offlineMode == true) return dimmed(_row(context, track));
    return FutureBuilder<Track>(
      future: musify.withRelease(track),
      // Read from [track] as it is now; the wait only says when to look again.
      builder: (context, _) => _row(context, musify.named(track)),
    );
  }

  Widget _row(BuildContext context, Track original) {
    final library = context.read<LibraryService?>();
    final (track, _) = library == null
        ? context.select(
            (UserLibrary user) => _snapshot(user.resolveForDisplay(original)),
          )
        : context.select(
            (LibraryService library) =>
                _snapshot(library.resolveForDisplay(original)),
          );
    final offline = context.select(
      (PlayerService player) => player.offlineMode,
    );
    final onDevice = !track.isLocal || offline
        ? context.select(
            (UserLibrary user) => user.playableFileForDisplay(original) != null,
          )
        : false;
    final (job, waiting, failed, retryScheduled) = context
        .select<DownloadService, (DownloadJob?, bool, bool, bool)>((downloads) {
          final job = downloads.jobFor(track);
          if (job == null || job.done) return (null, false, false, false);
          return (
            job.error == null ? job : null,
            job.waiting,
            job.error != null,
            job.retryScheduled,
          );
        });
    final (isCurrent, isPlaying) = context.select((PlayerService player) {
      final current = player.current?.id == original.id;
      return (current, current && player.playing);
    });
    final unavailable = offline && !onDevice;
    final plays = context.select<SettingsService?, bool>((s) => s?.playCounts ?? false) ? PlayCounts.of(original.id) : null;
    final showProgress = !offline && !waiting && job != null;
    final scheme = Theme.of(context).colorScheme;
    final selection = SongSelection.maybeOf(context);
    final selected = selection?.contains(original) ?? false;
    // Several songs are picked and this is one: menus act on all of them.
    bool showForSelection(Offset at) {
      if (selection == null || !selected || selection.chosen.length < 2) {
        if (!selected) selection?.clear();
        return false;
      }
      showSelectionMenu(context, selection.chosen, at, playlist: selection.playlist);
      return true;
    }

    // Right-click opens the same menu as ⋮ (desktop).
    final row = SelectableRow(child: GestureDetector(
      onSecondaryTapUp: (d) {
        if (showForSelection(d.globalPosition)) return;
        showTrackMenuAt(context, track, d.globalPosition, playlist: playlist);
      },
      child: ListTile(
        tileColor: selected ? scheme.primary.withValues(alpha: .18) : null,
        contentPadding: const EdgeInsets.only(left: 16, right: 0),
        // The artist sits inside the title (for the table), which would make
        // this a one-line tile with covers touching: keep the two-line height.
        minTileHeight: TrackColumns.rowHeight,
        horizontalTitleGap: 12,
        onTap: unavailable
            ? null
            : selection == null
            ? onTap
            : () {
                final keys = HardwareKeyboard.instance;
                if (selection.click(original,
                    toggle: keys.isMetaPressed || keys.isControlPressed,
                    range: keys.isShiftPressed)) {
                  return;
                }
                onTap?.call();
              },
        onLongPress: () => showTrackActions(context, track, playlist: playlist),
        leading: _numbered(context, Stack(
          children: [
            Artwork(
              track: track,
              resolveLocalArt: false,
              bytes: track.artBytes,
              url: track.artUrl,
              size: 48,
              radius: 4,
              icon: track.isRadio
                  ? Icons.radio_rounded
                  : Icons.music_note_rounded,
              name: track.isRadio ? track.title : null,
            ),
            if (isCurrent)
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Icon(
                    isPlaying ? Icons.equalizer_rounded : Icons.pause_rounded,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        )),
        title: _spread(context, track, Text(
          track.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isCurrent ? scheme.primary : null,
            fontWeight: FontWeight.w500,
            fontSize: 15,
          ),
        ), Row(
          children: [
            if (onDevice && !track.isLocal)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Icon(
                  Icons.download_done_rounded,
                  size: 14,
                  color: scheme.primary,
                ),
              ),
            if (failed || waiting)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Tooltip(
                  message: tr(
                    retryScheduled
                        ? 'Download interrupted. Will retry automatically.'
                        : failed
                        ? 'Download failed. Open the song menu to retry.'
                        : 'Download paused',
                  ),
                  child: Icon(
                    failed
                        ? Icons.error_outline_rounded
                        : Icons.pause_circle_outline_rounded,
                    size: 14,
                    color: failed ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (showProgress)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: SizedBox(
                  width: 12,
                  height: 12,
                  child: ValueListenableBuilder<double>(
                    valueListenable: job.progressListenable,
                    builder: (context, progress, _) => CircularProgressIndicator(
                      strokeWidth: 2,
                      value: progress == 0 ? null : progress,
                    ),
                  ),
                ),
              ),
            if (track.explicit && !unavailable)
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: ExplicitBadge(),
              ),
            Expanded(
              // As a table each artist is a link; the album has its own column.
              child: columns != null && !unavailable && !track.isPodcast && track.artist != 'Unknown artist'
                  ? Row(children: [
                      Flexible(
                        child: ArtistLinks(
                          artists: track.artist,
                          style: const TextStyle(),
                          onTap: (name) => openArtistOf(context, track, named: name),
                        ),
                      ),
                      if (!track.isLocal) Text(' • ${track.origin.label}', maxLines: 1),
                    ])
                  : Text(
                      unavailable ? tr('Unavailable offline') : subtitleFor(track, showAlbum: showAlbum && columns == null),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
            ),
            if (plays != null && !unavailable)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(tr('{0} plays', [PlayCounts.short(plays)]), maxLines: 1),
              ),
          ],
        )),
        trailing:
            trailing ??
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?action,
                if (columns != null)
                  SizedBox(
                    width: TrackColumns.buttonWidth + 16,
                    child: showLike && track.isPlayable ? LikeButton(track: track, size: 20) : null,
                  )
                else if (inPlaceOfLike != null)
                  inPlaceOfLike!
                else if (showLike && track.isPlayable)
                  LikeButton(track: track, size: 20),
                if (columns != null)
                  SizedBox(
                    width: TrackColumns.durationWidth,
                    child: Text(
                      track.duration == null ? '' : formatDuration(track.duration!),
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                    ),
                  ),
                Builder(
                  builder: (button) => IconButton(
                    tooltip: tr('More'),
                    iconSize: 20,
                    icon: const Icon(Icons.more_horiz_rounded),
                    onPressed: () {
                      final box = button.findRenderObject() as RenderBox;
                      if (showForSelection(box.localToGlobal(box.size.center(Offset.zero)))) return;
                      showTrackActions(context, track, playlist: playlist);
                    },
                  ),
                ),
              ],
            ),
      ),
    ));
    // With the mouse, a song can be dragged onto a playlist.
    final dragged = selected ? selection!.chosen : [track];
    final tile = track.isRadio || !track.isPlayable
        ? row
        : SongDrag(
            songs: dragged,
            label: dragged.length == 1 ? track.title : songCountText(dragged.length),
            context: context,
            child: row,
          );
    // Only on touch screens: on a laptop, a sideways trackpad scroll would
    // count as a swipe and queue songs by accident (the menu has Add to queue).
    if (!swipeToQueue || !track.isPlayable || !(Platform.isAndroid || Platform.isIOS)) return tile;
    return Dismissible(
      key: ValueKey(track.id),
      direction: DismissDirection.startToEnd,
      dismissThresholds: const {DismissDirection.startToEnd: 0.25},
      background: Container(
        color: scheme.primaryContainer,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 24),
        child: Row(
          children: [
            Icon(Icons.queue_music_rounded, color: scheme.onPrimaryContainer),
            const SizedBox(width: 12),
            Text(
              tr('Add to queue'),
              style: TextStyle(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
      confirmDismiss: (_) async {
        context.read<PlayerService>().addToQueue(track);
        toast(context, tr('Added to queue'));
        return false; // the row springs back
      },
      child: tile,
    );
  }
}
