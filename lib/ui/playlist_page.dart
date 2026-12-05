import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart' show songCount;

import '../services/library.dart';
import '../services/player.dart';
import '../services/user_library.dart';
import 'widgets/artwork.dart';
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
    final cover = tracks.where((t) => t.artBytes != null || t.artUrl != null).firstOrNull;

    return Scaffold(
      appBar: AppBar(actions: [
        PopupMenuButton<String>(
          onSelected: (v) async {
            if (v == 'rename') {
              final name = await askName(context, title: 'Rename playlist', initial: playlist.name);
              if (name != null && name.trim().isNotEmpty) user.renamePlaylist(playlist, name);
            } else if (v == 'delete') {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text('Delete “${playlist.name}”?'),
                  content: const Text('The songs stay in your library.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (ok == true && context.mounted) {
                user.deletePlaylist(playlist);
                Navigator.pop(context);
              }
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'rename', child: Text('Rename')),
            PopupMenuItem(value: 'delete', child: Text('Delete playlist')),
          ],
        ),
      ]),
      bottomNavigationBar: const MiniPlayer(),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Wrap(spacing: 24, runSpacing: 16, crossAxisAlignment: WrapCrossAlignment.end, children: [
              Artwork(bytes: cover?.artBytes, url: cover?.artUrl, size: 180, radius: 20, icon: Icons.queue_music_rounded),
              Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(playlist.name, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Playlist • ${songCount(tracks.length)}', style: TextStyle(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  FilledButton.icon(
                    onPressed: tracks.isEmpty ? null : () => player.playQueue(tracks),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('Play'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: tracks.isEmpty ? null : () => player.playQueue(tracks, shuffled: true),
                    icon: const Icon(Icons.shuffle_rounded),
                    label: const Text('Shuffle'),
                  ),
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
                ]),
              ]),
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
              onTap: () => player.playQueue(tracks, start: i),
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
      onSelected: (v) async {
        if (!v) {
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Remove downloads?'),
              content: const Text('Songs in this playlist that aren’t liked or in another offline playlist will be deleted from this device. They stay in the playlist and can still stream.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
              ],
            ),
          );
          if (ok != true) return;
        }
        user.setOffline(playlist, v);
        if (v && context.mounted) toast(context, 'Downloading “${playlist.name}”');
      },
    );
  }
}
