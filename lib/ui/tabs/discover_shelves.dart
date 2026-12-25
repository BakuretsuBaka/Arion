import '../category_page.dart';
import '../../sources/youtube_music.dart';
import '../widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/errors.dart';
import '../../core/request_cancellation.dart';
import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/player.dart';
import '../../services/search_ranking.dart';
import '../../services/settings.dart';
import '../../sources/saavn.dart';
import '../../sources/source.dart';
import '../podcast_pages.dart';
import '../widgets/artwork.dart';
import '../widgets/play_overlay.dart';
import '../widgets/result_cards.dart';
import '../widgets/source_errors.dart';
import '../widgets/track_actions.dart';

/// New releases, charts and editorial playlists from the online sources.
class DiscoverShelves extends StatefulWidget {
  const DiscoverShelves({super.key});

  @override
  State<DiscoverShelves> createState() => _DiscoverShelvesState();
}

class _DiscoverShelvesState extends State<DiscoverShelves> {
  List<DiscoverShelf>? _shelves;
  final Map<String, String> _errors = {};
  RequestCancellation? _request;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started || !TickerMode.valuesOf(context).enabled) return;
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (TickerMode.valuesOf(context).enabled) {
        _load();
      } else {
        _started = false;
      }
    });
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_request != null) return;
    final request = RequestCancellation();
    setState(() {
      _request = request;
      _errors.clear();
    });
    final settings = context.read<SettingsService>();
    final sources = context
        .read<List<OnlineSource>>()
        .where((s) => settings.sourceEnabled(s.id))
        .toList();
    final perSource = [for (final source in sources) source.cachedDiscover];
    if (_shelves == null && perSource.any((shelves) => shelves.isNotEmpty)) {
      setState(() => _shelves = interleave(perSource));
    }
    await Future.wait([
      for (final (index, source) in sources.indexed)
        () async {
          try {
            perSource[index] = await request
                .run(source.discover)
                .timeout(source is SaavnSource ? SaavnSource.requestTimeout : const Duration(seconds: 35));
          } catch (error) {
            if (request.isCancelled) return;
            _errors[source.name] = friendlyError(error);
          }
          if (!mounted || request.isCancelled) return;
          final available = interleave(perSource);
          if (available.isNotEmpty) setState(() => _shelves = available);
        }(),
    ]);
    request.cancel();
    if (!mounted) return;
    setState(() {
      _shelves = interleave(perSource);
      _request = null;
    });
  }

  @override
  Widget build(BuildContext context) => Reloadable(onReload: _load, child: _shelvesView(context));

  Widget _shelvesView(BuildContext context) {
    final shelves = _shelves;
    final scheme = Theme.of(context).colorScheme;
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Discover'),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                if (shelves?.isNotEmpty ?? false)
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).refreshIndicatorSemanticLabel,
                    onPressed: _request == null ? _load : null,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
              ],
            ),
          ),
        ),
        const SliverToBoxAdapter(child: PopularPodcasts()),
        if (shelves == null)
          const SliverToBoxAdapter(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
            ),
          )
        else if (shelves.isEmpty)
          SliverToBoxAdapter(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr('Couldn’t load anything to discover'),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _request == null ? _load : null,
                      child: Text(tr('Try again')),
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: shelves.length,
            itemBuilder: (context, index) {
              final shelf = shelves[index];
              final queue = [for (final item in shelf.items) ?item.track];
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Flexible(
                          child: Text(
                            shelf.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            shelf.source.name,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (shelf.items.firstOrNull?.collectionType == 'category')
                    _Categories(shelf: shelf)
                  else
                  CardRow(
                    children: [
                      for (final r in shelf.items)
                        if (r.kind == ResultKind.track && r.track != null)
                          _SongCard(
                            track: r.track!,
                            queue: queue,
                            from: shelf.title,
                          )
                        else if (r.kind == ResultKind.artist)
                          ArtistCard(result: r, source: shelf.source)
                        else
                          CollectionCard(
                            result: r,
                            source: shelf.source,
                            showSource: false,
                          ),
                    ],
                  ),
                ],
              );
            },
          ),
        SliverToBoxAdapter(
          child: SourceErrors(
            errors: Map.of(_errors),
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          ),
        ),
      ],
    );
  }
}

/// Moods and genres as chips: one scrolling line on a phone, wrapped where
/// there is room.
class _Categories extends StatelessWidget {
  const _Categories({required this.shelf});
  final DiscoverShelf shelf;

  @override
  Widget build(BuildContext context) {
    final source = shelf.source;
    final chips = [
      for (final r in shelf.items)
        ActionChip(
          label: Text(r.title),
          onPressed: source is! YouTubeMusicSource
              ? null
              : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CategoryPage(title: r.title, params: r.collectionId!, source: source))),
        ),
    ];
    return LayoutBuilder(
      builder: (context, size) => Align(
        alignment: Alignment.centerLeft,
        child: size.maxWidth < 600
            ? SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [for (final c in chips) Padding(padding: const EdgeInsets.only(right: 8), child: c)]),
              )
            : Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Wrap(spacing: 8, runSpacing: 8, children: chips)),
      ),
    );
  }
}

class _SongCard extends StatelessWidget {
  const _SongCard({
    required this.track,
    required this.queue,
    required this.from,
  });
  final Track track;
  final List<Track> queue;
  final String from;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => context.read<PlayerService>().playQueue(
        queue,
        start: queue.indexOf(track),
        from: from,
      ),
      onLongPress: () => showTrackActions(context, track),
      onSecondaryTapUp: (d) =>
          showTrackMenuAt(context, track, d.globalPosition),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PlayOverlay(
            onPlay: () => context.read<PlayerService>().playQueue(
              queue,
              start: queue.indexOf(track),
              from: from,
            ),
            child: Artwork(url: track.artUrl, radius: 16),
          ),
          const SizedBox(height: 8),
          Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Text(
            track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
