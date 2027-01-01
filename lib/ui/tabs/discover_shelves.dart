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
import '../../services/user_library.dart';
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
  /// What each source that was asked came back with, by its id: a shelf can
  /// carry another source's name, when that one stood in.
  Map<String, List<DiscoverShelf>>? _found;

  /// The sources last asked; null before the first time.
  Set<String>? _asked;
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

  /// Asks every source that is on, or with [only], just those: what the others
  /// sent stays.
  Future<void> _load({Set<String>? only}) async {
    if (_request != null) return;
    final request = RequestCancellation();
    final settings = context.read<SettingsService>();
    final sources = context
        .read<List<OnlineSource>>()
        .where((s) => settings.sourceEnabled(s.id))
        .toList();
    setState(() {
      _request = request;
      // Only the ones really asked now: any other switched on meanwhile is
      // still to be.
      _asked = {if (only != null) ...?_asked, for (final s in sources) if (only == null || only.contains(s.id)) s.id};
      if (only == null) {
        _errors.clear();
      } else {
        _errors.removeWhere((name, _) => sources.any((s) => s.name == name && only.contains(s.id)));
      }
    });
    bool wanted(OnlineSource s) => only == null || only.contains(s.id);
    final perSource = [for (final s in sources) wanted(s) ? s.cachedDiscover : _found?[s.id] ?? const <DiscoverShelf>[]];
    // A source that is off for now keeps what it sent: it isn't asked again
    // when switched back on.
    final kept = only == null ? null : _found;
    Map<String, List<DiscoverShelf>> found() => {...?kept, for (final (i, s) in sources.indexed) s.id: perSource[i]};
    if (_found == null && perSource.any((shelves) => shelves.isNotEmpty)) {
      setState(() => _found = found());
    }
    await Future.wait([
      for (final (index, source) in sources.indexed)
        if (wanted(source)) () async {
          try {
            perSource[index] = await request
                .run(source.discover)
                .timeout(source is SaavnSource ? SaavnSource.requestTimeout : const Duration(seconds: 35));
          } catch (error) {
            if (request.isCancelled) return;
            _errors[source.name] = friendlyError(error);
          }
          if (!mounted || request.isCancelled) return;
          if (perSource.any((shelves) => shelves.isNotEmpty)) setState(() => _found = found());
        }(),
    ]);
    request.cancel();
    if (!mounted) return;
    setState(() {
      _found = found();
      _request = null;
    });
  }

  @override
  Widget build(BuildContext context) => Reloadable(onReload: _load, child: _shelvesView(context));

  /// [shelf] without the artists you chose not to hear.
  DiscoverShelf _allowed(DiscoverShelf shelf) {
    final user = context.read<UserLibrary>();
    bool blocked(OnlineResult r) => switch (r.track) {
      final t? => user.blocks(t),
      null when r.kind == ResultKind.artist => user.isBlocked(r.title),
      null when r.collectionType == 'album' && !r.podcast => r.subtitle.split(' • ').any(user.blocksCredit),
      null => false,
    };
    return DiscoverShelf(shelf.title, [for (final r in shelf.items) if (!blocked(r)) r], shelf.source);
  }

  Widget _shelvesView(BuildContext context) {
    final sources = context.read<List<OnlineSource>>();
    final on = context.select<SettingsService, String>(
      (s) => [for (final x in sources) if (s.sourceEnabled(x.id)) x.id].join(','),
    ).split(',');
    // One switched on since they were asked: ask again.
    final asked = _asked;
    if (asked != null && _request == null && TickerMode.valuesOf(context).enabled) {
      final added = {for (final id in on) if (id.isNotEmpty && !asked.contains(id)) id};
      if (added.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _load(only: added);
        });
      }
    }
    final found = _found;
    final blocked = context.select((UserLibrary? user) => user?.blockedArtists.join('\n') ?? '');
    final sent = found == null ? null : interleave([for (final id in on) found[id] ?? const <DiscoverShelf>[]]);
    final shelves = blocked.isEmpty ? sent : sent?.map(_allowed).where((shelf) => shelf.items.isNotEmpty).toList();
    final off = {for (final x in sources) if (!on.contains(x.id)) x.name};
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
            errors: {for (final e in _errors.entries) if (!off.contains(e.key)) e.key: e.value},
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          ),
        ),
      ],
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
            // With the song, so one without a cover of its own gets one looked up.
            child: Artwork(url: track.artUrl, track: track, radius: 16),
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
