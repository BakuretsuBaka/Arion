import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart' show songCount;

import '../../services/library.dart';
import '../../services/player.dart';
import '../widgets/track_tile.dart';
import 'empty_library.dart';

class SongsTab extends StatefulWidget {
  const SongsTab({super.key, required this.onGoOnline});
  final VoidCallback onGoOnline;

  @override
  State<SongsTab> createState() => _SongsTabState();
}

class _SongsTabState extends State<SongsTab> {
  SongSort sort = SongSort.title;
  bool reverse = false;

  static const labels = {
    SongSort.title: 'Title',
    SongSort.artist: 'Artist',
    SongSort.album: 'Album',
    SongSort.recentlyAdded: 'Recently added',
    SongSort.duration: 'Duration',
  };

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    if (lib.tracks.isEmpty) return EmptyLibrary(onGoOnline: widget.onGoOnline);
    final list = lib.sorted(sort, reverse: reverse);
    return Column(children: [
      SortBar(
        label: labels[sort]!,
        count: songCount(list.length),
        reverse: reverse,
        onReverse: () => setState(() => reverse = !reverse),
        options: labels.values.toList(),
        onSelect: (i) => setState(() => sort = SongSort.values[i]),
        onShuffle: () => player.playQueue(list, shuffled: true, from: 'Your Library'),
      ),
      Expanded(
        child: ListView.builder(
          itemCount: list.length,
          itemBuilder: (context, i) => TrackTile(track: list[i], onTap: () => player.playQueue(list, start: i, from: 'Your Library')),
        ),
      ),
    ]);
  }
}

class SortBar extends StatelessWidget {
  const SortBar({
    super.key,
    required this.label,
    required this.count,
    required this.reverse,
    required this.onReverse,
    required this.options,
    required this.onSelect,
    this.onShuffle,
  });

  final String label;
  final String count;
  final bool reverse;
  final VoidCallback onReverse;
  final List<String> options;
  final ValueChanged<int> onSelect;
  final VoidCallback? onShuffle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        IconButton(
          onPressed: onReverse,
          icon: Icon(reverse ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 20),
        ),
        PopupMenuButton<int>(
          onSelected: onSelect,
          itemBuilder: (_) => [for (var i = 0; i < options.length; i++) PopupMenuItem(value: i, child: Text(options[i]))],
          child: Padding(padding: const EdgeInsets.all(8), child: Text(label)),
        ),
        const Spacer(),
        Text(count, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
        if (onShuffle != null) IconButton(onPressed: onShuffle, icon: const Icon(Icons.shuffle_rounded, size: 20)),
      ]),
    );
  }
}
