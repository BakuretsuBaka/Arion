import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../services/downloads.dart';
import '../services/player.dart';
import '../services/settings.dart';
import 'widgets/artwork.dart';
import 'widgets/mini_player.dart';
import 'widgets/track_tile.dart';

/// A header + track list, used for albums, artists and online collections.
class CollectionPage extends StatelessWidget {
  const CollectionPage({
    super.key,
    required this.title,
    required this.subtitle,
    this.tracks,
    this.loader,
    this.artBytes,
    this.artUrl,
  });

  final String title;
  final String subtitle;
  final List<Track>? tracks;
  final Future<List<Track>> Function()? loader;
  final Uint8List? artBytes;
  final String? artUrl;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: const MiniPlayer(),
      body: tracks != null
          ? _body(context, tracks!)
          : FutureBuilder<List<Track>>(
              future: loader!(),
              builder: (context, snap) {
                if (snap.hasError) return Center(child: Text('Could not load: ${snap.error}'));
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                return _body(context, snap.data!);
              },
            ),
    );
  }

  Widget _body(BuildContext context, List<Track> list) {
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final downloadable = list.where((t) => t.isDownloadable).toList();
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Wrap(
              spacing: 20,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                Artwork(bytes: artBytes, url: artUrl, size: 180, radius: 20, icon: Icons.album_rounded),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text('$subtitle • ${list.length} songs', style: TextStyle(color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 16),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        FilledButton.icon(
                          onPressed: list.isEmpty ? null : () => player.playQueue(list),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('Play'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: list.isEmpty ? null : () => player.playQueue(list, shuffled: true),
                          icon: const Icon(Icons.shuffle_rounded),
                          label: const Text('Shuffle'),
                        ),
                        if (downloadable.isNotEmpty)
                          OutlinedButton.icon(
                            onPressed: () {
                              final folder = context.read<SettingsService>().downloadFolder;
                              final dl = context.read<DownloadService>();
                              for (final t in downloadable) {
                                dl.download(t, folder);
                              }
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Downloading ${downloadable.length} songs to $folder')));
                            },
                            icon: const Icon(Icons.download_rounded),
                            label: const Text('Download all'),
                          ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (list.isEmpty) const SliverFillRemaining(child: Center(child: Text('No playable songs here'))),
        SliverList.builder(
          itemCount: list.length,
          itemBuilder: (context, i) => TrackTile(track: list[i], onTap: () => player.playQueue(list, start: i)),
        ),
      ],
    );
  }
}
