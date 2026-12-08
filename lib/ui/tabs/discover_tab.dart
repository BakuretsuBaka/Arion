import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../sources/source.dart';
import '../widgets/artwork.dart';
import '../widgets/result_cards.dart';
import '../widgets/source_errors.dart';
import '../widgets/track_actions.dart';
import 'search_tab.dart' show interleave;
import '../../l10n/tr.dart';

/// New releases, charts and editorial playlists from the online sources.
class DiscoverTab extends StatefulWidget {
  const DiscoverTab({super.key});

  @override
  State<DiscoverTab> createState() => _DiscoverTabState();
}

class _DiscoverTabState extends State<DiscoverTab> with AutomaticKeepAliveClientMixin {
  List<DiscoverShelf>? _shelves;
  final Map<String, String> _errors = {};
  bool _loading = false;
  bool _started = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started || !TickerMode.valuesOf(context).enabled) return;
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _errors.clear();
    });
    final settings = context.read<SettingsService>();
    final sources =
        context.read<List<OnlineSource>>().where((s) => s.streamable && settings.sourceEnabled(s.id)).toList();
    final perSource = List<List<DiscoverShelf>>.filled(sources.length, const []);
    await Future.wait([
      for (final (index, source) in sources.indexed)
        () async {
          try {
            perSource[index] = await source.discover().timeout(const Duration(seconds: 35));
          } catch (error) {
            _errors[source.name] = '$error'.replaceFirst(RegExp(r'^(Exception|HttpException): '), '');
          }
          if (!mounted) return;
          final available = interleave(perSource);
          if (available.isNotEmpty) setState(() => _shelves = available);
        }(),
    ]);
    if (!mounted) return;
    setState(() {
      _shelves = interleave(perSource);
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final shelves = _shelves;
    final scheme = Theme.of(context).colorScheme;
    if (shelves == null) return const Center(child: CircularProgressIndicator());
    if (shelves.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off_rounded, size: 56, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(tr('Couldn’t load anything to discover'), textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: _load, child: Text(tr('Try again'))),
          ]),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: shelves.length + 1,
        itemBuilder: (context, index) {
          if (index == shelves.length) {
            return SourceErrors(errors: Map.of(_errors), padding: const EdgeInsets.fromLTRB(20, 16, 20, 0));
          }
          final shelf = shelves[index];
          final queue = [for (final item in shelf.items) ?item.track];
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Flexible(
                  child: Text(shelf.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(shelf.source.name, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                ),
              ]),
            ),
            CardRow(children: [
              for (final r in shelf.items)
                if (r.kind == ResultKind.track && r.track != null)
                  _SongCard(track: r.track!, queue: queue, from: shelf.title)
                else
                  CollectionCard(result: r, source: shelf.source, showSource: false),
            ]),
          ]);
        },
      ),
    );
  }
}

class _SongCard extends StatelessWidget {
  const _SongCard({required this.track, required this.queue, required this.from});
  final Track track;
  final List<Track> queue;
  final String from;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => context.read<PlayerService>().playQueue(queue, start: queue.indexOf(track), from: from),
      onLongPress: () => showTrackActions(context, track),
      onSecondaryTapUp: (d) => showTrackMenuAt(context, track, d.globalPosition),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Stack(children: [
          Artwork(url: track.artUrl, radius: 16),
          Positioned(
            right: 8,
            bottom: 8,
            child: CircleAvatar(
              radius: 18,
              backgroundColor: scheme.primary,
              child: Icon(Icons.play_arrow_rounded, color: scheme.onPrimary),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(track.artist,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
      ]),
    );
  }
}
