import 'package:flutter/material.dart';

import '../core/errors.dart';
import '../l10n/tr.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'widgets/mini_player.dart';
import 'widgets/result_cards.dart';

/// The playlists YouTube Music keeps under one mood or genre.
class CategoryPage extends StatefulWidget {
  const CategoryPage({super.key, required this.title, required this.params, required this.source});
  final String title;
  final String params;
  final YouTubeMusicSource source;

  @override
  State<CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<CategoryPage> {
  late Future<List<DiscoverShelf>> _shelves = widget.source.category(widget.params);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    bottomNavigationBar: const MiniPlayer(),
    body: FutureBuilder<List<DiscoverShelf>>(
      future: _shelves,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        final shelves = snapshot.data ?? const <DiscoverShelf>[];
        if (shelves.isEmpty) {
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(snapshot.hasError ? friendlyError(snapshot.error!) : tr('No songs found'), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => setState(() => _shelves = widget.source.category(widget.params)),
                child: Text(tr('Try again')),
              ),
            ]),
          );
        }
        return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
          for (final shelf in shelves) ...[
            if (shelf.title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                child: Text(shelf.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
            CardRow(children: [for (final r in shelf.items) CollectionCard(result: r, source: widget.source, showSource: false)]),
          ],
        ]);
      },
    ),
  );
}
