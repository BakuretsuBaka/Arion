import 'widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/player.dart';
import '../sources/source.dart';
import 'widgets/artwork.dart';
import 'widgets/track_actions.dart' show PlayRow;
import 'widgets/mini_player.dart';
import 'widgets/result_cards.dart';
import 'widgets/track_tile.dart';
import '../l10n/tr.dart';

/// An online artist: popular songs plus albums, singles and playlists.
class ArtistPage extends StatefulWidget {
  const ArtistPage({super.key, required this.artist, required this.source});
  final OnlineResult artist;
  final OnlineSource source;

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  late Future<ArtistPageData> _future = widget.source.artist(widget.artist);
  bool _allSongs = false;

  @override
  Widget build(BuildContext context) {
    return Reloadable(onReload: () => setState(() => _future = widget.source.artist(widget.artist)), child: Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: const MiniPlayer(),
      body: FutureBuilder<ArtistPageData>(
        future: _future,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text(tr('Could not load: {0}', [snap.error])));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          return _body(context, snap.data!);
        },
      ),
    ));
  }

  Widget _heading(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(s, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      );

  Widget _body(BuildContext context, ArtistPageData data) {
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final songs = data.topSongs.where((t) => t.isPlayable).toList();
    final shown = _allSongs ? songs : songs.take(5).toList();
    final byType = <String, List<OnlineResult>>{};
    for (final c in data.collections) {
      byType.putIfAbsent(c.collectionType, () => []).add(c);
    }
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Center(
        child: ClipOval(child: Artwork(url: data.image ?? widget.artist.artUrl, size: 180, radius: 0, icon: Icons.person_rounded)),
      ),
      const SizedBox(height: 16),
      Text(widget.artist.title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      if ((data.subtitle ?? '').isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(data.subtitle!, textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
      if (songs.isNotEmpty) ...[
        const SizedBox(height: 16),
        Center(
          child: PlayRow(
            onPlay: () => player.playQueue(songs, from: widget.artist.title),
          ),
        ),
        _heading('Popular'),
        for (final t in shown) TrackTile(track: t, onTap: () => player.playQueue(songs, start: songs.indexOf(t), from: widget.artist.title)),
        if (songs.length > 5)
          Center(
            child: TextButton(
              onPressed: () => setState(() => _allSongs = !_allSongs),
              child: Text(_allSongs ? tr('Show less') : tr('See more')),
            ),
          ),
      ],
      for (final (type, label) in [('album', 'Albums'), ('playlist', 'Playlists'), ('collection', 'More')])
        if (byType[type] case final list? when list.isNotEmpty) ...[
          _heading(label),
          CardRow(children: [
            for (final r in list) CollectionCard(result: r, source: widget.source, showSource: false),
          ]),
        ],
    ]);
  }
}
