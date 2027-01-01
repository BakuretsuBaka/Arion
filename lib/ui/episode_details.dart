import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../sources/podcasts.dart';

/// Who is in an episode, its chapters and its transcript, as far as the feed
/// has them. A chapter or a timed line plays from there.
Future<void> showEpisodeDetails(BuildContext context, Track track) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  constraints: const BoxConstraints(maxWidth: 720),
  builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: EpisodeDetails(track: track)),
);

typedef _Details = ({PodcastEpisode? episode, List<({Duration at, String title})> chapters, List<({Duration? at, String text})> transcript});

class EpisodeDetails extends StatefulWidget {
  const EpisodeDetails({super.key, required this.track});
  final Track track;

  @override
  State<EpisodeDetails> createState() => _EpisodeDetailsState();
}

class _EpisodeDetailsState extends State<EpisodeDetails> {
  late Future<_Details> _details = _load();

  Future<_Details> _load() async {
    final podcasts = context.read<PodcastSource>();
    final extras = context.read<SettingsService?>()?.podcastExtras ?? true;
    final feed = await podcasts.feed(widget.track.showFeed!);
    final episode = feed.episodes.where((e) => e.id == widget.track.id).firstOrNull;
    if (!extras) return (episode: episode, chapters: const <({Duration at, String title})>[], transcript: const <({Duration? at, String text})>[]);
    // One file that can't be had leaves the rest.
    Future<String> file(String url) => podcasts.file(url).catchError((_) => '');
    final chapters = episode?.chaptersUrl;
    final transcript = episode?.transcript;
    return (
      episode: episode,
      chapters: chapters == null ? const <({Duration at, String title})>[] : PodcastSource.parseChapters(await file(chapters)),
      transcript: transcript == null ? const <({Duration? at, String text})>[] : PodcastSource.parseTranscript(await file(transcript.url), transcript.type),
    );
  }

  Future<void> _playFrom(Duration at) async {
    final player = context.read<PlayerService>();
    if (player.current?.id == widget.track.id) {
      await player.seek(at);
      if (!player.playing) await player.toggle();
    } else {
      await player.playQueue([widget.track], startAt: at);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
    );
    Widget timed(Duration? at, String text) => ListTile(
      leading: at == null ? null : Text(_clock(at), style: TextStyle(color: scheme.primary, fontFeatures: const [FontFeature.tabularFigures()])),
      title: Text(text),
      onTap: at == null ? null : () => _playFrom(at),
    );
    return FutureBuilder<_Details>(
      future: _details,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) {
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(friendlyError(snapshot.error!), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: () => setState(() {
                _details = _load();
              }), child: Text(tr('Try again'))),
            ]),
          );
        }
        final (:episode, :chapters, :transcript) = snapshot.data!;
        final extras = context.read<SettingsService?>()?.podcastExtras ?? true;
        final people = extras ? episode?.people ?? const <({String name, String role})>[] : const <({String name, String role})>[];
        final rows = <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(widget.track.title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          ),
          if (extras && episode != null && episode.numbering.isNotEmpty)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text(episode.numbering, style: TextStyle(color: scheme.onSurfaceVariant))),
          if (episode != null && episode.description.trim().isNotEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(20, 12, 20, 4), child: SelectableText(episode.description.trim(), style: const TextStyle(height: 1.4))),
          if (people.isNotEmpty) ...[
            heading(tr('People')),
            for (final p in people) ListTile(leading: const Icon(Icons.person_outline_rounded), title: Text(p.name), subtitle: Text(p.role)),
          ],
          if (chapters.isNotEmpty) ...[heading(tr('Chapters')), for (final c in chapters) timed(c.at, c.title)],
          if (transcript.isNotEmpty) heading(tr('Transcript')),
        ];
        if (people.isEmpty && chapters.isEmpty && transcript.isEmpty && (episode?.description ?? '').trim().isEmpty) {
          rows.add(Padding(
            padding: const EdgeInsets.all(20),
            child: Text(tr('This podcast gives no chapters, transcript or people for this episode.'), style: TextStyle(color: scheme.onSurfaceVariant)),
          ));
        }
        return ListView.builder(
          padding: const EdgeInsets.only(top: 16, bottom: 32),
          itemCount: rows.length + transcript.length,
          itemBuilder: (context, i) => i < rows.length ? rows[i] : timed(transcript[i - rows.length].at, transcript[i - rows.length].text),
        );
      },
    );
  }

  static String _clock(Duration d) {
    final s = d.inSeconds;
    final rest = '${(s ~/ 60 % 60).toString().padLeft(s >= 3600 ? 2 : 1, '0')}:${(s % 60).toString().padLeft(2, '0')}';
    return s >= 3600 ? '${s ~/ 3600}:$rest' : rest;
  }
}
