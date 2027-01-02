import 'widgets/file_drop.dart';
import 'widgets/hide_keyboard.dart';
import '../services/lyrics.dart';
import '../services/sharing.dart';
import 'widgets/copyable.dart';
import 'widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/play_context.dart';
import '../core/track.dart' show Track, formatDuration;

import '../services/library.dart';
import '../services/player.dart';
import '../services/user_library.dart';
import 'playlist_actions.dart';
import 'widgets/mini_player.dart';
import 'widgets/playlist_track_tools.dart';
import 'widgets/track_table.dart';
import 'widgets/track_actions.dart';
import 'widgets/song_selection.dart';
import 'widgets/track_tile.dart';
import 'widgets/when_settled.dart';
import '../l10n/tr.dart';

class PlaylistPage extends StatefulWidget {
  const PlaylistPage({super.key, required this.playlist});
  final Playlist playlist;

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  PlaylistTrackView _view = const PlaylistTrackView();

  /// The view Play was last pressed in: changed since, Play means the songs
  /// as they are listed now.
  PlaylistTrackView _played = const PlaylistTrackView();

  @override
  Widget build(BuildContext context) {
    final playlist = widget.playlist;
    final user = context.watch<UserLibrary>();
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final entries = [
      for (final (i, id) in playlist.trackIds.indexed)
        if (lib.byId(id) case final track?) (i, track),
    ];
    final tracks = [for (final entry in entries) entry.$2];
    final length = tracks.fold(Duration.zero, (sum, track) => sum + (track.duration ?? Duration.zero));
    if (_view.query.isNotEmpty) context.select((LyricsService? l) => l?.searchRevision);
    final visible = _view.apply(
      tracks,
      onDevice: (track) => user.playableFileForDisplay(track) != null,
      addedAt: (track) => playlist.addedAt(track.id),
    );
    final offline = context.select(
      (PlayerService service) => service.offlineMode,
    );
    final playable = offline
        ? visible
              .where((track) => user.playableFileForDisplay(track) != null)
              .toList()
        : visible.where((track) => track.isPlayable).toList();
    // Deleted from elsewhere (e.g. its menu in Your Library): nothing to show.
    if (!user.playlists.contains(playlist)) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(tr('This playlist was deleted'))),
      );
    }
    void edit() => editPlaylistDetails(context, playlist);
    final playContext = PlayContext.playlist(playlist.id, playlist.name);
    final table = TrackColumns.fits(context);
    Widget songTile(Track track, int index) => TrackTile(
      track: track,
      playlist: playlist,
      columns: table ? TrackColumns(number: index + 1, added: playlist.addedAt(track.id)) : null,
      onTap: !offline && !track.isPlayable
          ? null
          : () => player.playQueue(
              visible,
              start: index,
              from: playlist.name,
              context: playContext,
            ),
    );

    final playRow = PlayRow(
                    playFirst: table,
                    smart: true,
                    playing: _view.sameAs(_played) ? playContext : null,
                    onPlay: playable.isEmpty
                        ? null
                        : () {
                            _played = _view;
                            player.playQueue(
                              playable,
                              from: playlist.name,
                              context: playContext,
                            );
                          },
                  );
    final tools = PlaylistTrackTools(
      view: _view,
      compact: table,
      inline: table,
      onChanged: (value) => setState(() => _view = value),
    );

    return Copyable(onCopy: () => tracks.isEmpty ? null : () => sharePlaylist(context, playlist, tracks), child: Reloadable(onReload: () => rescanLibrary(context), child: Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: const MiniPlayer(),
      body: FileDrop.playlist(playlist, child: SongSelection(tracks: visible, playlist: playlist, child: HideKeyboardOnScroll(child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Wrap(
                spacing: 24,
                runSpacing: 16,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Tooltip(
                    message: tr('Edit details'),
                    child: InkWell(
                      onTap: edit,
                      child: PlaylistCover(
                        playlist: playlist,
                        size: 180,
                        radius: 6,
                      ),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: edit,
                        child: Text(
                          playlist.name,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                      if (playlist.description != null) ...[
                        const SizedBox(height: 4),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: Text(
                            playlist.description!,
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        [
                          tr('Playlist • {0}', [songCountText(tracks.length)]),
                          if (length > Duration.zero) formatDuration(length),
                        ].join(' • '),
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(table ? 20 : 12, 0, table ? 12 : 20, 8),
              child: Row(
                children: [
                  if (table) ...[playRow, const SizedBox(width: 12)],
                  Expanded(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        IconButton(
                          tooltip: tr('Add to queue'),
                          icon: const Icon(Icons.queue_music_rounded),
                          onPressed: playable.isEmpty
                              ? null
                              : () {
                                  player.addAllToQueue(playable);
                                  toast(
                                    context,
                                    tr('Added {0} to the queue', [
                                      songCountText(playable.length),
                                    ]),
                                  );
                                },
                        ),
                        _OfflineToggle(playlist: playlist),
                        IconButton(
                          tooltip: tr('More options for {0}', [playlist.name]),
                          icon: const Icon(Icons.more_horiz_rounded),
                          onPressed: () => showPlaylistMenu(
                            context,
                            playlist,
                            onDeleted: () => Navigator.maybePop(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!table)
                    playRow
                  else if (tracks.isNotEmpty || _view.filtered)
                    tools,
                ],
              ),
            ),
          ),
          if (!table && (tracks.isNotEmpty || _view.filtered))
            SliverToBoxAdapter(child: tools),
          if (table && visible.isNotEmpty) SliverToBoxAdapter(
              child: TrackTableHeader(view: _view, onChanged: (value) => setState(() => _view = value)),
            ),
          if (visible.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text(
                  tr(
                    _view.filtered
                        ? 'No matching songs'
                        : 'Add songs from Search with ⋮ → Add to playlist',
                  ),
                ),
              ),
            )
          else
            WhenSettled(
              builder: (context, settled) => _view.canReorder
                  ? SliverReorderableList(
                      itemCount: settled ? entries.length : 0,
                      onReorderItem: (from, newIndex) {
                        if (from == newIndex) return;
                        // The index among the rows before the dragged one is removed.
                        final to = newIndex > from ? newIndex + 1 : newIndex;
                        final target = to == entries.length
                            ? entries.last.$1 + 1
                            : entries[to].$1;
                        user.movePlaylistTrack(
                          playlist,
                          entries[from].$1,
                          target,
                        );
                      },
                      itemBuilder: (context, i) =>
                          ReorderableDelayedDragStartListener(
                            key: ValueKey('${entries[i].$2.id}#${entries[i].$1}'),
                            index: i,
                            child: songTile(entries[i].$2, i),
                          ),
                    )
                  : SliverList.builder(
                      itemCount: settled ? visible.length : 0,
                      itemBuilder: (context, i) => songTile(visible[i], i),
                    ),
            ),
        ],
      )))),
    )));
  }
}

/// The same download button as albums and online playlists.
class _OfflineToggle extends StatelessWidget {
  const _OfflineToggle({required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final on = user.isOffline(playlist);
    final (done, total) = user.offlineProgress(playlist, forDisplay: true);
    return DownloadButton(
      on: on,
      done: done,
      total: total,
      onPressed: () => setPlaylistOffline(context, playlist, !on),
    );
  }
}
