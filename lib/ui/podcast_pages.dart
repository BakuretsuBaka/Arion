import 'widgets/reload.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../l10n/tr.dart';
import '../services/player.dart';
import '../services/podcast_library.dart';
import '../services/settings.dart';
import '../sources/podcasts.dart';
import 'widgets/artwork.dart';
import 'widgets/open_once.dart';
import 'widgets/result_cards.dart' show CardRow;
import 'widgets/track_actions.dart' show showTrackActions, toast;
import 'widgets/when_settled.dart';
import 'widgets/mini_player.dart';

void openPodcastShow(BuildContext context, PodcastShow show) {
  openOnce(Navigator.of(context), 'podcast:${show.feedUrl}', (_) => PodcastPage(show: show));
}

/// "42 min" or "1 hr 5 min".
String _length(Duration d) {
  final minutes = (d.inSeconds / 60).ceil().clamp(1, 100000);
  return minutes >= 60 ? tr('{0} hr {1} min', ['${minutes ~/ 60}', '${minutes % 60}']) : tr('{0} min', ['$minutes']);
}

/// Plays [episode] and then the newer episodes of the show, oldest first.
Future<void> _playEpisode(BuildContext context, List<PodcastEpisode> episodes, int index) {
  final queue = [episodes[index].toTrack(), for (final e in episodes.sublist(0, index).reversed) e.toTrack()];
  return context.read<PlayerService>().playQueue(queue, start: 0, shuffled: false, from: episodes[index].show.title);
}

/// A show: who makes it, a Follow button and every episode.
class PodcastPage extends StatefulWidget {
  const PodcastPage({super.key, required this.show});
  final PodcastShow show;

  @override
  State<PodcastPage> createState() => _PodcastPageState();
}

class _PodcastPageState extends State<PodcastPage> {
  late Future<PodcastFeed> _feed;
  bool _fullDescription = false;

  @override
  void initState() {
    super.initState();
    _feed = _load();
  }

  Future<PodcastFeed> _load() async {
    final feed = await context.read<PodcastSource>().feed(widget.show.feedUrl);
    return feed.preferArt(widget.show.artUrl);
  }

  void _retry() => setState(() => _feed = _load());

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Reloadable(onReload: _retry, child: Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(),
      body: FutureBuilder<PodcastFeed>(
        future: _feed,
        builder: (context, snapshot) {
          final feed = snapshot.data;
          final show = feed?.show ?? widget.show;
          final episodes = feed?.episodes ?? const <PodcastEpisode>[];
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Wrap(
                    spacing: 24,
                    runSpacing: 16,
                    crossAxisAlignment: WrapCrossAlignment.end,
                    children: [
                      Artwork(url: show.artUrl, size: 180, radius: 8, icon: Icons.podcasts_rounded),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(show.title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                            if (show.author.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(show.author, style: TextStyle(color: scheme.onSurfaceVariant)),
                            ],
                            const SizedBox(height: 4),
                            Text(tr('Podcast'), style: TextStyle(color: scheme.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Builder(builder: (context) {
                      final podcasts = context.watch<PodcastLibrary>();
                      final following = podcasts.isFollowing(show.feedUrl);
                      return OutlinedButton(
                        onPressed: () => following ? podcasts.unfollow(show.feedUrl) : podcasts.follow(show),
                        child: Text(following ? tr('Following') : tr('Follow')),
                      );
                    }),
                  ),
                ),
              ),
              if (show.description.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: InkWell(
                          onTap: () => setState(() => _fullDescription = !_fullDescription),
                          child: Text(
                            show.description,
                            maxLines: _fullDescription ? null : 4,
                            overflow: _fullDescription ? null : TextOverflow.ellipsis,
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (snapshot.connectionState != ConnectionState.done)
                const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())))
              else if (snapshot.hasError)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(children: [
                      Text(tr('Couldn’t load this podcast: {0}', [friendlyError(snapshot.error!)]), textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton.tonal(onPressed: _retry, child: Text(tr('Try again'))),
                    ]),
                  ),
                )
              else ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Text(tr('All episodes'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  ),
                ),
                WhenSettled(
                  builder: (context, settled) => SliverList.builder(
                    itemCount: settled ? episodes.length : 0,
                    itemBuilder: (context, i) => EpisodeTile(
                      episode: episodes[i],
                      onPlay: () => _playEpisode(context, episodes, i),
                    ),
                  ),
                ),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          );
        },
      ),
    ));
  }
}

class EpisodeTile extends StatelessWidget {
  const EpisodeTile({super.key, required this.episode, required this.onPlay});
  final PodcastEpisode episode;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final track = episode.toTrack();
    final podcasts = context.watch<PodcastLibrary>();
    final (current, playing) = context.select<PlayerService, (bool, bool)>((p) => (p.current?.id == track.id, p.playing));
    final played = podcasts.isPlayed(track);
    final progress = podcasts.progress(track);
    final left = podcasts.remaining(track);
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    final date = episode.published == null ? null : MaterialLocalizations.of(context).formatShortDate(episode.published!);
    final meta = [
      ?date,
      if (left != null && !played) tr('{0} left', [_length(left)]) else if (episode.duration != null) _length(episode.duration!),
    ].join(' • ');
    return InkWell(
      onTap: onPlay,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              episode.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 15,
                color: current ? scheme.primary : (played ? scheme.onSurfaceVariant : null),
              ),
            ),
            if (episode.description.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(episode.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: muted),
            ],
            const SizedBox(height: 8),
            Row(children: [
              if (played) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.check_circle_rounded, size: 16, color: scheme.primary)),
              Expanded(child: Text(played ? [tr('Played'), ?date].join(' • ') : meta, style: muted)),
              IconButton(
                tooltip: tr('Add to queue'),
                icon: const Icon(Icons.add_to_queue_rounded),
                onPressed: () {
                  context.read<PlayerService>().addToQueue(track);
                  toast(context, tr('Added to queue'));
                },
              ),
              IconButton(
                tooltip: tr('More options for {0}', [episode.title]),
                icon: const Icon(Icons.more_horiz_rounded),
                onPressed: () => showTrackActions(context, track),
              ),
              IconButton.filled(
                tooltip: current && playing ? tr('Pause') : tr('Play'),
                icon: Icon(current && playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                onPressed: current ? context.read<PlayerService>().toggle : onPlay,
              ),
            ]),
            if (progress != null && !played)
              Padding(
                padding: const EdgeInsets.only(top: 6, right: 8),
                child: LinearProgressIndicator(value: progress, minHeight: 3),
              ),
          ],
        ),
      ),
    );
  }
}

/// Podcast results of a search.
class PodcastSearchResults extends StatefulWidget {
  const PodcastSearchResults({super.key, required this.query});
  final String query;

  @override
  State<PodcastSearchResults> createState() => _PodcastSearchResultsState();
}

class _PodcastSearchResultsState extends State<PodcastSearchResults> {
  late Future<List<PodcastShow>> _results;

  @override
  void initState() {
    super.initState();
    _results = context.read<PodcastSource>().search(widget.query);
  }

  @override
  void didUpdateWidget(PodcastSearchResults old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) _results = context.read<PodcastSource>().search(widget.query);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<List<PodcastShow>>(
      future: _results,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) {
          return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr('Search failed: {0}', [friendlyError(snapshot.error!)]))));
        }
        final shows = snapshot.data ?? const <PodcastShow>[];
        if (shows.isEmpty) return Center(child: Text(tr('No results for “{0}”', [widget.query])));
        return ListView.builder(
          itemCount: shows.length,
          itemBuilder: (context, i) => ListTile(
            leading: Artwork(url: shows[i].artUrl, size: 48, radius: 6, icon: Icons.podcasts_rounded),
            title: Text(shows[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              [tr('Podcast'), if (shows[i].author.isNotEmpty) shows[i].author].join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            onTap: () => openPodcastShow(context, shows[i]),
          ),
        );
      },
    );
  }
}

/// The shows matching a search, as one row among the results under All.
/// [orElse] is shown when there are none.
class PodcastSearchRow extends StatelessWidget {
  const PodcastSearchRow({super.key, required this.query, required this.heading, this.orElse = const SizedBox.shrink()});
  final String query;
  final Widget heading;
  final Widget orElse;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<PodcastShow>>(
      future: context.read<PodcastSource>().search(query),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const SizedBox.shrink();
        final shows = snapshot.data ?? const <PodcastShow>[];
        if (shows.isEmpty) return orElse;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          heading,
          CardRow(
            children: [
              for (final show in shows.take(12)) PodcastCard(show),
            ],
          ),
        ]);
      },
    );
  }
}

/// A show's cover and name, as a card in a row.
class PodcastCard extends StatelessWidget {
  const PodcastCard(this.show, {super.key});
  final PodcastShow show;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => openPodcastShow(context, show),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Artwork(url: show.artUrl, radius: 16, icon: Icons.podcasts_rounded),
        const SizedBox(height: 8),
        Text(show.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(show.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
      ]),
    );
  }
}

/// Apple's podcast charts in Discover; nothing while podcasts are off or when
/// the charts can't be loaded.
class PopularPodcasts extends StatelessWidget {
  const PopularPodcasts({super.key});

  /// The country of the system language ("de_DE" → "de").
  static String get _country {
    final match = RegExp(r'^[a-zA-Z]{2,3}[_-](?:[a-zA-Z]{4}[_-])?([a-zA-Z]{2})\b').firstMatch(Platform.localeName);
    return match?.group(1)?.toLowerCase() ?? 'us';
  }

  @override
  Widget build(BuildContext context) {
    if (!context.select<SettingsService, bool>((s) => s.podcasts)) return const SizedBox.shrink();
    return FutureBuilder<List<PodcastShow>>(
      future: context.read<PodcastSource>().popular(_country),
      builder: (context, snapshot) {
        final shows = snapshot.data ?? const <PodcastShow>[];
        if (shows.isEmpty) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
            child: Text(tr('Popular podcasts'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          ),
          CardRow(children: [for (final show in shows) PodcastCard(show)]),
        ]);
      },
    );
  }
}

/// The shows you follow, in Your Library.
class PodcastsLibraryView extends StatelessWidget {
  const PodcastsLibraryView({super.key, required this.onGoSearch});
  final VoidCallback onGoSearch;

  @override
  Widget build(BuildContext context) {
    final shows = context.watch<PodcastLibrary>().shows;
    final scheme = Theme.of(context).colorScheme;
    if (shows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Column(children: [
          Text(tr('Follow podcasts from Search to see them here.'), style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(onPressed: onGoSearch, icon: const Icon(Icons.search_rounded), label: Text(tr('Find podcasts'))),
        ]),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: shows.length,
      itemBuilder: (context, i) => ListTile(
        leading: Artwork(url: shows[i].artUrl, size: 56, radius: 6, icon: Icons.podcasts_rounded),
        title: Text(shows[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [tr('Podcast'), if (shows[i].author.isNotEmpty) shows[i].author].join(' • '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: () => openPodcastShow(context, shows[i]),
      ),
    );
  }
}

/// Home: episodes to pick up again and the shows you follow. Nothing at all
/// while podcasts are switched off.
class PodcastShelves extends StatelessWidget {
  const PodcastShelves({super.key});

  @override
  Widget build(BuildContext context) {
    if (!context.select<SettingsService, bool>((s) => s.podcasts)) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final podcasts = context.watch<PodcastLibrary>();
    final continuing = podcasts.continueListening;
    final shows = podcasts.shows;
    if (continuing.isEmpty && shows.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final scheme = Theme.of(context).colorScheme;

    Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(s, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
    );
    Widget shelf(int count, Widget Function(int) card) => SizedBox(
      height: 214,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: count,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (_, i) => card(i),
      ),
    );
    Widget card({required Widget art, required String title, required String subtitle, required VoidCallback onTap}) => SizedBox(
      width: 140,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          art,
          const SizedBox(height: 8),
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
        ]),
      ),
    );

    return SliverToBoxAdapter(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (continuing.isNotEmpty) ...[
          heading(tr('Continue listening')),
          shelf(continuing.length, (i) {
            final t = continuing[i];
            final left = podcasts.remaining(t);
            return card(
              art: Artwork(url: t.artUrl, size: 140, radius: 16, icon: Icons.podcasts_rounded),
              title: t.title,
              subtitle: left == null ? t.artist : tr('{0} left', [_length(left)]),
              onTap: () => context.read<PlayerService>().playQueue([t], start: 0, shuffled: false, from: t.artist),
            );
          }),
        ],
        if (shows.isNotEmpty) ...[
          heading(tr('Your podcasts')),
          shelf(shows.length, (i) => card(
            art: Artwork(url: shows[i].artUrl, size: 140, radius: 16, icon: Icons.podcasts_rounded),
            title: shows[i].title,
            subtitle: shows[i].author,
            onTap: () => openPodcastShow(context, shows[i]),
          )),
        ],
      ]),
    );
  }
}
