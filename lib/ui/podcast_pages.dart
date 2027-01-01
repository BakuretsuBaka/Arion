import 'widgets/copyable.dart';
import 'saved_episodes.dart';
import 'widgets/reload.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/page_share.dart';
import '../services/song_code.dart';
import 'song_code_dialog.dart';
import '../services/podcast_share.dart';
import '../services/user_library.dart';
import 'episode_details.dart';
import '../services/downloads.dart';
import '../core/track.dart';
import '../core/errors.dart';
import '../l10n/tr.dart';
import '../services/player.dart';
import '../services/podcast_library.dart';
import '../services/settings.dart';
import '../sources/archive.dart';
import '../sources/podcasts.dart';
import '../sources/source.dart';
import 'widgets/artwork.dart';
import 'widgets/open_once.dart';
import 'widgets/result_cards.dart' show CardRow, CollectionCard, openCollection;
import 'widgets/track_actions.dart' show isPhone, showTrackActions, showTrackMenuAt, queuedToast, toggleEpisode;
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

  void _retry() => setState(() {
    _feed = _load();
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Copyable(onCopy: () => () => sharePodcast(context, feedUrl: widget.show.feedUrl, title: widget.show.title), child: Reloadable(onReload: _retry, child: Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(actions: [
        IconButton(
          tooltip: isPhone ? tr('Share') : tr('Copy link'),
          icon: Icon(isPhone ? Icons.share_rounded : Icons.link_rounded),
          onPressed: () => sharePodcast(context, feedUrl: widget.show.feedUrl, title: widget.show.title),
        ),
        IconButton(
          tooltip: tr('Arion code'),
          icon: const Icon(Icons.qr_code_rounded),
          onPressed: () async {
            final link = await showLink(context, widget.show.feedUrl, widget.show.title);
            if (!context.mounted) return;
            await showPageCode(context, title: widget.show.title, subtitle: tr('Podcast'),
                code: pageCode(CodeKind.show, title: widget.show.title, subtitle: tr('Podcast'), link: link));
          },
        ),
      ]),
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
                      return Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        OutlinedButton(
                          onPressed: () => following ? podcasts.unfollow(show.feedUrl) : podcasts.follow(show),
                          child: Text(following ? tr('Following') : tr('Follow')),
                        ),
                        if (show.funding case final funding? when context.watch<SettingsService?>()?.podcastExtras ?? false)
                          Tooltip(
                            message: funding.label.isEmpty ? funding.url : '${funding.label}\n${funding.url}',
                            child: TextButton.icon(
                              icon: const Icon(Icons.volunteer_activism_outlined, size: 18),
                              label: Text(tr('Support this show')),
                              onPressed: () => launchUrl(Uri.parse(funding.url), mode: LaunchMode.externalApplication),
                            ),
                          ),
                        if (following)
                          Tooltip(
                            message: tr('Downloads the newest episode and removes it once you’ve heard it'),
                            child: FilterChip(
                              avatar: const Icon(Icons.download_rounded, size: 18),
                              label: Text(tr('Download new episodes')),
                              showCheckmark: false,
                              selected: podcasts.autoDownloads(show.feedUrl),
                              onSelected: (on) => podcasts.setAutoDownload(show.feedUrl, on),
                            ),
                          ),
                      ]);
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
    )));
  }
}

class EpisodeTile extends StatelessWidget {
  EpisodeTile({super.key, required PodcastEpisode episode, required this.onPlay})
      : track = episode.toTrack(),
        published = episode.published,
        description = episode.description,
        numbering = episode.numbering,
        withShow = false;

  /// A saved episode, outside its show's page: with the show's name and cover.
  EpisodeTile.saved({super.key, required this.track, required this.onPlay, this.withShow = true})
      : published = track.addedAt,
        description = '',
        numbering = '';

  final Track track;
  final DateTime? published;
  final String description;

  /// "S2 E14", as far as the feed numbers it.
  final String numbering;
  final bool withShow;

  /// Null when it can't be played now.
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final podcasts = context.watch<PodcastLibrary>();
    final (current, playing) = context.select<PlayerService, (bool, bool)>((p) => (p.current?.id == track.id, p.playing));
    final (saved, onDevice) = context.select<UserLibrary?, (bool, bool)>(
      (u) => (u?.isEpisodeSaved(track) ?? false, u?.playableFileForDisplay(track) != null),
    );
    final downloading = context.select<DownloadService?, bool>((d) {
      final job = d?.jobFor(track);
      return job != null && !job.done && job.error == null;
    });
    final played = podcasts.isPlayed(track);
    final progress = podcasts.progress(track);
    final left = podcasts.remaining(track);
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    final date = published == null ? null : MaterialLocalizations.of(context).formatShortDate(published!);
    final meta = [
      if (withShow) track.album,
      if (numbering.isNotEmpty && (context.watch<SettingsService?>()?.podcastExtras ?? false)) numbering,
      ?date,
      if (left != null && !played) tr('{0} left', [_length(left)]) else if (track.duration != null) _length(track.duration!),
    ].join(' • ');
    return InkWell(
      onTap: onPlay,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              if (withShow) ...[
                Artwork(url: track.artUrl, size: 48, radius: 6, icon: Icons.podcasts_rounded),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  track.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: current ? scheme.primary : (played ? scheme.onSurfaceVariant : null),
                  ),
                ),
              ),
            ]),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 4),
              // The whole of it, with the chapters.
              InkWell(
                onTap: track.showFeed == null ? null : () => showEpisodeDetails(context, track),
                child: Text(description, maxLines: 2, overflow: TextOverflow.ellipsis, style: muted),
              ),
            ],
            const SizedBox(height: 8),
            Row(children: [
              if (played) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.check_circle_rounded, size: 16, color: scheme.primary)),
              if (onDevice)
                Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.download_done_rounded, size: 16, color: scheme.primary))
              else if (downloading)
                const Padding(padding: EdgeInsets.only(right: 8), child: SizedBox.square(dimension: 12, child: CircularProgressIndicator(strokeWidth: 2))),
              Expanded(child: Text(played ? [tr('Played'), ?date].join(' • ') : meta, style: muted)),
              IconButton(
                tooltip: saved ? tr('Remove from Your Episodes') : tr('Save to Your Episodes'),
                icon: Icon(saved ? Icons.bookmark_rounded : Icons.bookmark_add_outlined, color: saved ? scheme.primary : null),
                onPressed: () => toggleEpisode(context, track),
              ),
              IconButton(
                tooltip: tr('Add to queue'),
                icon: const Icon(Icons.add_to_queue_rounded),
                onPressed: () {
                  context.read<PlayerService>().addToQueue(track);
                  queuedToast(context);
                },
              ),
              IconButton(
                tooltip: tr('More options for {0}', [track.title]),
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
  const PodcastSearchResults({super.key, required this.query, this.onOpen});
  final String query;

  /// Told the source and result of what is opened.
  final void Function(String source, OnlineResult result)? onOpen;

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
    Widget tile(String? art, String title, String subtitle, VoidCallback onTap) => ListTile(
          leading: Artwork(url: art, size: 48, radius: 6, icon: Icons.podcasts_rounded),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
          onTap: onTap,
        );
    return FutureBuilder<List<PodcastShow>>(
      future: _results,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        // archive.org is slower: the shows don't wait for it.
        return _ArchivePodcasts(
          query: widget.query,
          builder: (context, archive, hits, waiting) {
            final shows = snapshot.data ?? const <PodcastShow>[];
            if (shows.isEmpty && hits.isEmpty) {
              if (waiting) return const Center(child: CircularProgressIndicator());
              if (snapshot.hasError) {
                return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr('Search failed: {0}', [friendlyError(snapshot.error!)]))));
              }
              return Center(child: Text(tr('No results for “{0}”', [widget.query])));
            }
            return ListView.builder(
              itemCount: shows.length + hits.length,
              itemBuilder: (context, i) {
                if (i < shows.length) {
                  final show = shows[i];
                  return tile(show.artUrl, show.title, [tr('Podcast'), if (show.author.isNotEmpty) show.author].join(' • '),
                      () {
                    widget.onOpen?.call('', _showResult(show));
                    openPodcastShow(context, show);
                  });
                }
                final hit = hits[i - shows.length];
                return tile(hit.artUrl, hit.title, [hit.subtitle, archive!.name].join(' • '), () {
                  widget.onOpen?.call(archive.id, hit);
                  openCollection(context, hit, archive);
                });
              },
            );
          },
        );
      },
    );
  }
}

/// The podcasts archive.org has for a search, while it and podcasts are on.
class _ArchivePodcasts extends StatefulWidget {
  const _ArchivePodcasts({required this.query, required this.builder, this.inAll = false});
  final String query;

  /// Under All, only with Archive part of the main search.
  final bool inAll;
  final Widget Function(BuildContext context, ArchiveSource? source, List<OnlineResult> hits, bool waiting) builder;

  @override
  State<_ArchivePodcasts> createState() => _ArchivePodcastsState();
}

class _ArchivePodcastsState extends State<_ArchivePodcasts> {
  String? _asked;
  Future<List<OnlineResult>> _future = Future.value(const []);

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsService>();
    final source = context.read<List<OnlineSource>?>()?.whereType<ArchiveSource>().firstOrNull;
    final on = source != null &&
        settings.podcasts &&
        !settings.offlineMode &&
        settings.sourceEnabled(source.id) &&
        (!widget.inAll || settings.inAllSearch(source.id));
    final asked = on ? widget.query : null;
    if (asked != _asked) {
      _asked = asked;
      _future = on ? source.searchPodcasts(widget.query) : Future.value(const []);
    }
    return FutureBuilder<List<OnlineResult>>(
      future: _future,
      builder: (context, snapshot) {
        final waiting = snapshot.connectionState != ConnectionState.done;
        return widget.builder(context, source, waiting ? const [] : snapshot.data ?? const [], waiting);
      },
    );
  }
}

/// The shows matching a search, as one row among the results under All.
/// [orElse] is shown when there are none.
class PodcastSearchRow extends StatelessWidget {
  const PodcastSearchRow({super.key, required this.query, required this.heading, this.orElse = const SizedBox.shrink(), this.onOpen});
  final String query;
  final void Function(String source, OnlineResult result)? onOpen;
  final Widget heading;
  final Widget orElse;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<PodcastShow>>(
      future: context.read<PodcastSource>().search(query),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const SizedBox.shrink();
        final shows = snapshot.data ?? const <PodcastShow>[];
        return _ArchivePodcasts(
          query: query,
          inAll: true,
          builder: (context, archive, hits, waiting) {
            if (shows.isEmpty && hits.isEmpty) return waiting ? const SizedBox.shrink() : orElse;
            // A few places of the row are archive.org's, more when there are few shows.
            final kept = shows.take(12 - hits.length.clamp(0, 3)).toList();
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              heading,
              CardRow(
                children: [
                  for (final show in kept) PodcastCard(show, onOpen: () => onOpen?.call('', _showResult(show))),
                  for (final hit in hits.take(12 - kept.length))
                    CollectionCard(result: hit, source: archive!, onOpen: () => onOpen?.call(archive.id, hit)),
                ],
              ),
            ]);
          },
        );
      },
    );
  }
}

/// A show as a search result, to be kept among the recent ones.
OnlineResult _showResult(PodcastShow show) => OnlineResult(
    kind: ResultKind.collection,
    title: show.title,
    subtitle: '',
    artUrl: show.artUrl,
    pageUrl: show.feedUrl,
    author: show.author,
    podcast: true);

/// A show's cover and name, as a card in a row.
class PodcastCard extends StatelessWidget {
  const PodcastCard(this.show, {super.key, this.onOpen});
  final PodcastShow show;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        onOpen?.call();
        openPodcastShow(context, show);
      },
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
      return ListView(children: [
        const SavedEpisodesTile(),
        Padding(
          padding: const EdgeInsets.all(32),
          child: Column(children: [
            Text(tr('Follow podcasts from Search to see them here.'), style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(onPressed: onGoSearch, icon: const Icon(Icons.search_rounded), label: Text(tr('Find podcasts'))),
          ]),
        ),
      ]);
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: shows.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return const SavedEpisodesTile();
        final i = index - 1;
        return ListTile(
        leading: Artwork(url: shows[i].artUrl, size: 56, radius: 6, icon: Icons.podcasts_rounded),
        title: Text(shows[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [tr('Podcast'), if (shows[i].author.isNotEmpty) shows[i].author].join(' • '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: () => openPodcastShow(context, shows[i]),
        );
      },
    );
  }
}

/// Home: episodes to pick up again and the shows you follow. Nothing at all
/// while podcasts are switched off.
class PodcastShelves extends StatelessWidget {
  const PodcastShelves({super.key, this.offline = false});

  /// Only what plays without internet.
  final bool offline;

  @override
  Widget build(BuildContext context) {
    if (!context.select<SettingsService?, bool>((s) => s?.podcasts ?? false)) return const SliverToBoxAdapter(child: SizedBox.shrink());
    final podcasts = context.watch<PodcastLibrary>();
    // Followed as downloads come and go.
    if (offline) context.select((UserLibrary u) => (u.downloadsRevision, u.availabilityRevision));
    final user = offline ? context.read<UserLibrary>() : null;
    final continuing = [for (final t in podcasts.continueListening) if (user == null || user.playableFileForDisplay(t) != null) t];
    // A show's page needs its feed; its downloaded episodes don't.
    final shows = offline ? const <PodcastShow>[] : podcasts.shows;
    final saved = user?.downloadedEpisodes ?? const <Track>[];
    if (continuing.isEmpty && shows.isEmpty && saved.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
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
    Widget card({required Widget art, required String title, required String subtitle, required VoidCallback onTap, Track? episode}) => SizedBox(
      width: 140,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        // An episode has its menu here too, to mark it as played and so on.
        onSecondaryTapUp: episode == null ? null : (d) => showTrackMenuAt(context, episode, d.globalPosition),
        onLongPress: episode == null ? null : () => showTrackActions(context, episode),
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
              episode: t,
              onTap: () => context.read<PlayerService>().playQueue([t], start: 0, shuffled: false, from: t.artist),
            );
          }),
        ],
        if (saved.isNotEmpty) ...[
          heading(tr('Downloaded episodes')),
          shelf(saved.length, (i) => card(
            art: Artwork(track: saved[i], url: saved[i].artUrl, size: 140, radius: 16, icon: Icons.podcasts_rounded),
            title: saved[i].title,
            subtitle: saved[i].album,
            episode: saved[i],
            onTap: () => context.read<PlayerService>().playQueue(saved, start: i, shuffled: false, from: tr('Downloaded episodes')),
          )),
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
