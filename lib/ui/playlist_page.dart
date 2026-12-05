import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/play_context.dart';
import '../core/track.dart' show songCount;

import '../services/library.dart';
import '../services/player.dart';
import '../services/user_library.dart';
import 'playlist_actions.dart';
import 'widgets/mini_player.dart';
import 'widgets/track_actions.dart';
import 'widgets/track_tile.dart';

class PlaylistPage extends StatelessWidget {
  const PlaylistPage({super.key, required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final tracks = [for (final id in playlist.trackIds) ?lib.byId(id)];
    // Deleted from elsewhere (e.g. its menu in Your Library): nothing to show.
    if (!user.playlists.contains(playlist)) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('This playlist was deleted')));
    }
    void edit() => editPlaylistDetails(context, playlist);

    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: const MiniPlayer(),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Wrap(spacing: 24, runSpacing: 16, crossAxisAlignment: WrapCrossAlignment.end, children: [
              Tooltip(
                message: 'Edit details',
                child: InkWell(onTap: edit, child: PlaylistCover(playlist: playlist, size: 180, radius: 6)),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                InkWell(
                  onTap: edit,
                  child: Text(playlist.name, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                ),
                if (playlist.description != null) ...[
                  const SizedBox(height: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Text(playlist.description!, style: TextStyle(color: scheme.onSurfaceVariant)),
                  ),
                ],
                const SizedBox(height: 4),
                Text('Playlist • ${songCount(tracks.length)}', style: TextStyle(color: scheme.onSurfaceVariant)),
              ]),
            ]),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 20, 8),
            child: Row(children: [
              Expanded(
                child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                  IconButton(
                    tooltip: 'Add to queue',
                    icon: const Icon(Icons.queue_music_rounded),
                    onPressed: tracks.isEmpty
                        ? null
                        : () {
                            player.addAllToQueue(tracks);
                            toast(context, 'Added ${songCount(tracks.length)} to the queue');
                          },
                  ),
                  _OfflineToggle(playlist: playlist),
                  IconButton(
                    tooltip: 'More options for ${playlist.name}',
                    icon: const Icon(Icons.more_horiz_rounded),
                    onPressed: () => showPlaylistMenu(context, playlist, onDeleted: () => Navigator.maybePop(context)),
                  ),
                ]),
              ),
              PlayRow(
                onPlay: tracks.isEmpty ? null : () => player.playQueue(tracks, from: playlist.name, context: PlayContext.playlist(playlist.id, playlist.name)),
              ),
            ]),
          ),
        ),
        if (tracks.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Add songs from Search with ⋮ → Add to playlist')),
          ),
        SliverReorderableList(
          itemCount: tracks.length,
          onReorder: (a, b) => user.movePlaylistTrack(playlist, a, b),
          itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
            key: ValueKey('${tracks[i].id}#$i'),
            index: i,
            child: TrackTile(
              track: tracks[i],
              playlist: playlist,
              onTap: () => player.playQueue(tracks, start: i, from: playlist.name, context: PlayContext.playlist(playlist.id, playlist.name)),
            ),
          ),
        ),
      ]),
    );
  }
}

class _OfflineToggle extends StatelessWidget {
  const _OfflineToggle({required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final on = user.isOffline(playlist);
    final (done, total) = user.offlineProgress(playlist);
    final scheme = Theme.of(context).colorScheme;
    return FilterChip(
      avatar: Icon(on ? (done < total ? Icons.downloading_rounded : Icons.offline_pin_rounded) : Icons.download_for_offline_outlined,
          color: on ? scheme.primary : null),
      label: Text(on ? (done < total ? 'Downloading $done/$total' : 'Available offline') : 'Make available offline'),
      selected: on,
      showCheckmark: false,
      onSelected: (v) => setPlaylistOffline(context, playlist, v),
    );
  }
}
