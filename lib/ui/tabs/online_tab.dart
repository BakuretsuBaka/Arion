import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/track.dart';
import '../../services/downloads.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../sources/source.dart';
import '../collection_page.dart';
import '../widgets/artwork.dart';
import '../widgets/track_tile.dart';

class OnlineTab extends StatefulWidget {
  const OnlineTab({super.key, required this.sources});
  final List<OnlineSource> sources;

  @override
  State<OnlineTab> createState() => _OnlineTabState();
}

class _OnlineTabState extends State<OnlineTab> with AutomaticKeepAliveClientMixin {
  final _controller = TextEditingController();
  late String _sourceId = context.read<SettingsService>().defaultSource;
  Future<List<OnlineResult>>? _results;
  String _lastQuery = '';

  OnlineSource get _source => widget.sources.firstWhere((s) => s.id == _sourceId, orElse: () => widget.sources.first);

  @override
  bool get wantKeepAlive => true;

  void _search() {
    final q = _controller.text.trim();
    if (q.isEmpty) return;
    _lastQuery = q;
    setState(() => _results = _source.search(q));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: SearchBar(
          controller: _controller,
          hintText: 'Search songs on ${_source.name}',
          leading: const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.search_rounded)),
          trailing: [
            if (_controller.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(() => _controller.clear()),
              ),
          ],
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _search(),
          elevation: const WidgetStatePropertyAll(0),
          backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        ),
      ),
      SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final s in widget.sources)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  avatar: Icon(s.icon, size: 18),
                  label: Text(s.name),
                  selected: s.id == _sourceId,
                  onSelected: (_) {
                    setState(() => _sourceId = s.id);
                    if (_lastQuery.isNotEmpty) _search();
                  },
                ),
              ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
        child: Row(children: [
          Expanded(
            child: Text(_source.description, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ),
        ]),
      ),
      Expanded(
        child: _results == null
            ? _hint(context)
            : FutureBuilder<List<OnlineResult>>(
                future: _results,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snap.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.cloud_off_rounded, size: 48, color: scheme.error),
                          const SizedBox(height: 12),
                          Text('${_source.name} search failed', style: Theme.of(context).textTheme.titleMedium),
                          Text('${snap.error}', textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
                          const SizedBox(height: 12),
                          OutlinedButton(onPressed: _search, child: const Text('Retry')),
                        ]),
                      ),
                    );
                  }
                  final results = snap.data!;
                  if (results.isEmpty) return const Center(child: Text('No results'));
                  final playable = results.map((r) => r.track).whereType<Track>().where((t) => t.isPlayable).toList();
                  return ListView.builder(
                    padding: const EdgeInsets.only(bottom: 16),
                    itemCount: results.length,
                    itemBuilder: (context, i) => _ResultTile(
                      result: results[i],
                      source: _source,
                      onPlay: () {
                        final t = results[i].track!;
                        context.read<PlayerService>().playQueue(playable, start: playable.indexOf(t));
                      },
                    ),
                  );
                },
              ),
      ),
    ]);
  }

  Widget _hint(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.travel_explore_rounded, size: 64, color: scheme.primary),
          const SizedBox(height: 16),
          Text('Find music online', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(
            'Saavn and Internet Archive stream and download right in Arion.\n'
            'Musify and Lucida results open on their websites.',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ]),
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.result, required this.source, required this.onPlay});
  final OnlineResult result;
  final OnlineSource source;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final track = r.track;
    if (r.kind == ResultKind.track && track != null && track.isPlayable) {
      return TrackTile(
        track: track,
        onTap: onPlay,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          _DownloadButton(track: track),
          TrackMenuButton(track: track),
        ]),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: r.artUrl == null
          ? CircleAvatar(radius: 25, backgroundColor: scheme.secondaryContainer, child: Icon(source.icon, color: scheme.onSecondaryContainer))
          : Artwork(url: r.artUrl, size: 50, radius: 10, icon: Icons.album_rounded),
      title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(
        [r.subtitle, if (r.duration != null) formatDuration(r.duration)].where((s) => s.isNotEmpty).join(' • '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Icon(r.kind == ResultKind.collection ? Icons.chevron_right_rounded : Icons.open_in_new_rounded),
      onTap: () {
        if (r.kind == ResultKind.collection) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => CollectionPage(
                title: r.title,
                subtitle: r.subtitle.isEmpty ? source.name : r.subtitle,
                artUrl: r.artUrl,
                loader: () => source.expand(r),
              ),
            ),
          );
        } else if (r.pageUrl != null) {
          launchUrl(Uri.parse(r.pageUrl!), mode: LaunchMode.externalApplication);
        }
      },
    );
  }
}

class _DownloadButton extends StatelessWidget {
  const _DownloadButton({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final dl = context.watch<DownloadService>();
    final job = dl.jobFor(track);
    if (job != null && job.error == null && !job.done) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(value: job.progress == 0 ? null : job.progress, strokeWidth: 2.5)),
      );
    }
    return IconButton(
      tooltip: job?.error ?? (job?.done == true ? 'Downloaded' : 'Download'),
      icon: Icon(job?.done == true
          ? Icons.download_done_rounded
          : job?.error != null
              ? Icons.error_outline_rounded
              : Icons.download_rounded),
      onPressed: job?.done == true ? null : () => dl.download(track, context.read<SettingsService>().downloadFolder),
    );
  }
}
