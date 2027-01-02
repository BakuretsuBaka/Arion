import 'package:flutter/material.dart';
import 'package:provider/provider.dart';


import '../../services/lyrics.dart';
import '../../core/track_query.dart';
import '../../services/year_lookup.dart';
import '../../services/library.dart';
import '../../services/genre_lookup.dart';
import '../../services/player.dart';
import '../widgets/song_selection.dart';
import '../widgets/track_tile.dart';
import 'empty_library.dart';
import '../../l10n/tr.dart';

class SongsTab extends StatefulWidget {
  const SongsTab({super.key, required this.onGoOnline, this.query = ''});
  final VoidCallback onGoOnline;
  final String query;

  @override
  State<SongsTab> createState() => _SongsTabState();
}

class _SongsTabState extends State<SongsTab> {
  SongSort sort = SongSort.title;
  bool reverse = false;

  static Map<SongSort, String> get labels => {
    SongSort.title: tr('Title'),
    SongSort.artist: tr('Artist'),
    SongSort.album: tr('Album'),
    SongSort.recentlyAdded: tr('Recently added'),
    SongSort.duration: tr('Duration'),
  };

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    if (lib.tracks.isEmpty) return EmptyLibrary(onGoOnline: widget.onGoOnline);
    final q = widget.query.trim();
    // Lyrics are read as the search asks for them.
    if (q.isNotEmpty) context.select((LyricsService? l) => l?.searchRevision);
    final sorted = lib.sorted(sort, reverse: reverse);
    // A genre search looks up the genres of songs that have none yet.
    if (q.toLowerCase().contains('genre:')) GenreLookup.shared?.want(lib.tracks);
    if (q.toLowerCase().contains('year:')) YearLookup.shared?.want(lib.tracks);
    final list = q.isEmpty
        ? sorted
        : sorted.where(trackMatcher(q, genresOf: GenreLookup.genresOf, yearOf: YearLookup.yearFor)).toList();
    return Column(children: [
      SortBar(
        label: labels[sort]!,
        count: songCountText(list.length),
        reverse: reverse,
        onReverse: () => setState(() => reverse = !reverse),
        options: labels.values.toList(),
        onSelect: (i) => setState(() => sort = SongSort.values[i]),
        onShuffle: () => player.playQueue(list, shuffled: true, from: tr('Your Library')),
      ),
      Expanded(
        child: SongSelection(
          tracks: list,
          child: ListView.builder(
            itemCount: list.length,
            itemBuilder: (context, i) => TrackTile(track: list[i], onTap: () => player.playQueue(list, start: i, from: tr('Your Library'))),
          ),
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
          useRootNavigator: true,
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
