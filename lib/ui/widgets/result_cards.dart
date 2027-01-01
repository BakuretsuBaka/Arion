import 'package:flutter/material.dart';

import '../../sources/source.dart';
import '../artist_page.dart';
import '../collection_page.dart';
import '../podcast_pages.dart' show openPodcastShow;
import '../../sources/podcasts.dart' show PodcastShow;
import 'artwork.dart';
import 'card_menu.dart';
import 'open_once.dart';
import 'play_overlay.dart';
import 'track_actions.dart' show toast;
import 'package:provider/provider.dart';
import '../../core/errors.dart';
import '../../core/play_context.dart';
import '../../services/player.dart';
import '../../l10n/tr.dart';

/// The page of a show from the podcast directories, kept as a result.
void openPodcastResult(BuildContext context, OnlineResult r) => openPodcastShow(
    context, PodcastShow(feedUrl: r.pageUrl!, title: r.title, author: r.author, artUrl: r.artUrl));

/// The page of an online album, playlist or collection.
void openCollection(BuildContext context, OnlineResult r, OnlineSource source) {
  if (r.podcast && r.pageUrl != null) {
    openPodcastResult(context, r);
    return;
  }
  openOnce(
      Navigator.of(context),
      'collection:${source.id}:${r.collectionId}',
      (_) => CollectionPage(
        title: r.title,
        subtitle: r.subtitle.isEmpty ? source.name : r.subtitle,
        artUrl: r.artUrl,
        loader: () => source.expand(r),
        isAlbum: r.collectionType == 'album',
        pageUrl: r.pageUrl,
        playlistKey: r.collectionType == 'album' ? null : r.pageUrl ?? '${source.name}:${r.collectionId}',
        icon: r.collectionType == 'playlist' ? Icons.queue_music_rounded : Icons.album_rounded,
      ),
    );
}

/// An online album / playlist / collection as a square card; opens its tracks.
class CollectionCard extends StatelessWidget {
  const CollectionCard({super.key, required this.result, required this.source, this.showSource = true, this.onOpen});

  /// Told when it is opened or played.
  final VoidCallback? onOpen;
  final OnlineResult result;
  final OnlineSource source;
  final bool showSource;

  /// Plays the album or playlist without opening it.
  Future<void> _play(BuildContext context) async {
    onOpen?.call();
    final player = context.read<PlayerService>();
    try {
      final tracks = await source.expand(result);
      if (!context.mounted) return;
      if (tracks.isEmpty) {
        toast(context, tr('No songs found'));
        return;
      }
      await player.playQueue(
        tracks,
        from: result.title,
        // An album plays in order; a playlist follows your shuffle setting.
        shuffled: result.collectionType == 'album' ? false : null,
        context: PlayContext.collection(
          title: result.title,
          subtitle: result.subtitle.isEmpty ? source.name : result.subtitle,
          isAlbum: result.collectionType == 'album',
          tracks: tracks,
          artUrl: result.artUrl,
          pageUrl: result.pageUrl,
          playlistKey: result.collectionType == 'album' ? null : result.pageUrl ?? '${source.name}:${result.collectionId}',
        ),
      );
    } catch (error) {
      if (context.mounted) toast(context, friendlyError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = result;
    final scheme = Theme.of(context).colorScheme;
    final isPlaylist = r.collectionType == 'playlist';
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        onOpen?.call();
        openCollection(context, r, source);
      },
      onLongPress: r.podcast ? null : () => CardCollection.online(r, source).showMenu(context),
      onSecondaryTapUp: r.podcast ? null : (d) => CardCollection.online(r, source).showMenu(context, at: d.globalPosition),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        PlayOverlay(
          onPlay: () => _play(context),
          child: Artwork(url: r.artUrl, radius: 16, icon: isPlaylist ? Icons.queue_music_rounded : Icons.album_rounded),
        ),
        const SizedBox(height: 8),
        Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(
          [r.subtitle, if (showSource) source.name].where((s) => s.isNotEmpty).join(' • '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
        ),
      ]),
    );
  }
}

/// An online artist as a round avatar; opens the artist page.
class ArtistCard extends StatelessWidget {
  const ArtistCard({super.key, required this.result, required this.source, this.onTap, this.onOpen});

  /// Told when it is opened.
  final VoidCallback? onOpen;
  final OnlineResult result;
  final OnlineSource source;

  /// Instead of opening [result]'s page on [source].
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    void menu([Offset? at]) => showArtistCardMenu(
      context,
      result.title,
      at: at,
      leading: ClipOval(child: Artwork(url: result.artUrl, size: 48, radius: 0, icon: Icons.person_rounded)),
      result: onTap == null ? result : null,
      source: source,
    );
    return InkWell(
      borderRadius: BorderRadius.circular(80),
      onLongPress: menu,
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onTap: () {
        onOpen?.call();
        if (onTap case final tap?) return tap();
        openOnce(Navigator.of(context), artistPageKey(result.title), (_) => ArtistPage(artist: result, source: source));
      },
      child: Column(children: [
        ClipOval(child: Artwork(url: result.artUrl, radius: 0, icon: Icons.person_rounded)),
        const SizedBox(height: 8),
        Text(result.title,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(tr('Artist'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
      ]),
    );
  }
}

/// A horizontal row of fixed-width cards.
class CardRow extends StatelessWidget {
  const CardRow({super.key, required this.children, this.height = 222, this.width = 160});
  final List<Widget> children;
  final double height;
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          scrollDirection: Axis.horizontal,
          itemCount: children.length,
          separatorBuilder: (_, _) => const SizedBox(width: 14),
          itemBuilder: (context, i) => SizedBox(width: width, child: children[i]),
        ),
      );
}
