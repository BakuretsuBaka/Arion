import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/library.dart';
import '../../services/player.dart';
import '../../core/play_context.dart';
import '../../core/track.dart';
import '../../services/user_library.dart' show UserLibrary;
import '../collection_page.dart';
import '../playlist_actions.dart';
import '../playlist_page.dart';
import 'library_tab.dart' show likedGradient, openLikedSongs;
import '../widgets/track_actions.dart' show showTrackActions, showTrackMenuAt, toast;
import '../widgets/artwork.dart';
import 'empty_library.dart';
import '../../l10n/tr.dart';

class ForYouTab extends StatelessWidget {
  const ForYouTab({super.key, required this.onGoOnline});
  final VoidCallback onGoOnline;

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final user = context.watch<UserLibrary>();
    // Local songs carry their cover in memory only; take it from the library.
    final items = [
      for (final r in user.recent)
        if (r.track case final t?) RecentItem.song(lib.byId(t.id) ?? t) else r,
    ];
    // Songs played on their own, for playing them as a queue.
    final played = [for (final r in items) ?r.track];
    if (lib.tracks.isEmpty && items.isEmpty) return EmptyLibrary(onGoOnline: onGoOnline);

    final recent = lib.sorted(SongSort.recentlyAdded).take(12).toList();
    final rnd = Random(DateTime.now().day);
    final albums = ([...lib.albums]..shuffle(rnd)).take(6).toList();
    final artists = ([...lib.artists]..shuffle(rnd)).take(10).toList();

    Widget heading(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
          child: Text(s, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        );

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _QuickTiles(items: items, played: played),
        if (items.isNotEmpty) ...[
          heading('Recently played'),
          SizedBox(
            height: 196,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (context, i) {
                if (items[i].context case final c?) {
                  return SizedBox(
                    width: 140,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => openPlayContext(context, c),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        PlayContextArt(c, size: 140, radius: 16),
                        const SizedBox(height: 8),
                        Text(c.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(playContextSubtitle(c),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                      ]),
                    ),
                  );
                }
                final t = items[i].track!;
                return SizedBox(
                  width: 140,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => player.playQueue(played, start: played.indexOf(t), from: tr('Recently played')),
                    onLongPress: () => showTrackActions(context, t),
                    onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Artwork(track: t, bytes: t.artBytes, url: t.artUrl, size: 140, radius: 16),
                      const SizedBox(height: 8),
                      Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(t.artist,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                    ]),
                  ),
                );
              },
            ),
          ),
        ],
        if (recent.isNotEmpty) heading('Recently added'),
        SizedBox(
          height: 150,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: recent.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, i) {
              final t = recent[i];
              return InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => player.playQueue(recent, start: i, from: tr('Recently added')),
                child: SizedBox(
                  width: 280,
                  child: Stack(fit: StackFit.expand, children: [
                    Artwork(track: t, bytes: t.artBytes, url: t.artUrl, radius: 20),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        gradient: const LinearGradient(
                            begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87]),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                        Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70)),
                      ]),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
        if (albums.isNotEmpty) heading('Suggested albums'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 180, mainAxisSpacing: 12, crossAxisSpacing: 12),
            itemCount: albums.length,
            itemBuilder: (context, i) => InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CollectionPage(
                      title: albums[i].name,
                      subtitle: albums[i].artist,
                      tracks: albums[i].tracks,
                      artBytes: albums[i].artBytes,
                      artPath: albums[i].artPath,
                      artUrl: albums[i].artUrl,
                      isAlbum: true),
                ),
              ),
              child: Artwork(file: albums[i].artPath, bytes: albums[i].artBytes, url: albums[i].artUrl, radius: 16, icon: Icons.album_rounded),
            ),
          ),
        ),
        if (artists.isNotEmpty) heading('Suggested artists'),
        SizedBox(
          height: 130,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: artists.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, i) => InkWell(
              borderRadius: BorderRadius.circular(48),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CollectionPage(
                      title: artists[i].name,
                      subtitle: tr('{0} albums', [artists[i].albumCount]),
                      tracks: artists[i].tracks,
                      artBytes: artists[i].artBytes,
                      artPath: artists[i].artPath,
                      artUrl: artists[i].artUrl,
                      artistName: artists[i].name,
                      icon: Icons.person_rounded),
                ),
              ),
              child: SizedBox(
                width: 96,
                child: Column(children: [
                  ArtistArtwork(name: artists[i].name, file: artists[i].artPath, bytes: artists[i].artBytes, url: artists[i].artUrl, size: 96),
                  const SizedBox(height: 6),
                  Text(artists[i].name,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Spotify's shortcut grid at the top of Home: Liked Songs, your playlists
/// and what you played last, two per row (four on wide windows).
class _QuickTiles extends StatelessWidget {
  const _QuickTiles({required this.items, required this.played});
  final List<RecentItem> items;
  final List<Track> played;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final player = context.read<PlayerService>();
    final tiles = <Widget>[
      _QuickTile(
        title: tr('Liked Songs'),
        art: Container(
          decoration: const BoxDecoration(gradient: likedGradient),
          child: const Icon(Icons.favorite_rounded, color: Colors.white, size: 22),
        ),
        onTap: () => openLikedSongs(context),
      ),
      for (final pl in user.playlists.reversed.take(3))
        _QuickTile(
          title: pl.name,
          art: PlaylistCover(playlist: pl, size: 56, radius: 0),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl))),
          onMenu: () => showPlaylistMenu(context, pl),
        ),
    ];
    final shown = {'liked', for (final pl in user.playlists.reversed.take(3)) 'playlist:${pl.id}'};
    for (final r in items) {
      if (tiles.length >= 8) break;
      if (r.context case final c?) {
        if (!shown.add(c.key)) continue;
        tiles.add(_QuickTile(
          title: c.title,
          art: PlayContextArt(c, size: 56, radius: 0),
          onTap: () => openPlayContext(context, c),
        ));
        continue;
      }
      final t = r.track!;
      tiles.add(_QuickTile(
        title: t.title,
        art: Artwork(track: t, bytes: t.artBytes, url: t.artUrl, size: 56, radius: 0),
        playing: context.select((PlayerService p) => p.current?.id == t.id),
        onTap: () => player.playQueue(played, start: played.indexOf(t), from: tr('Recently played')),
        onMenu: () => showTrackActions(context, t),
        onMenuAt: (p) => showTrackMenuAt(context, t, p),
      ));
    }
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 900 ? 4 : 2;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: GridView.count(
          crossAxisCount: cols,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: (c.maxWidth - 32 - 8 * (cols - 1)) / cols / 56,
          children: tiles,
        ),
      );
    });
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({required this.title, required this.art, required this.onTap, this.onMenu, this.onMenuAt, this.playing = false});
  final String title;
  final Widget art;
  final VoidCallback onTap;
  final VoidCallback? onMenu;

  /// Right-click: a pop-up at the pointer; falls back to [onMenu].
  final void Function(Offset)? onMenuAt;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTapUp: onMenuAt != null
            ? (d) => onMenuAt!(d.globalPosition)
            : onMenu == null
                ? null
                : (_) => onMenu!(),
        child: Row(children: [
          SizedBox(width: 56, height: 56, child: art),
          const SizedBox(width: 10),
          Expanded(
            child: Text(title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: playing ? scheme.primary : null)),
          ),
          const SizedBox(width: 8),
        ]),
      ),
    );
  }
}

/// "Playlist", "Album • Artist", like Spotify's Recently played.
String playContextSubtitle(PlayContext c) => switch (c.kind) {
      'album' => ['Album', if (c.subtitle.isNotEmpty) c.subtitle].join(' • '),
      'online' => c.subtitle.isEmpty ? tr('Playlist') : c.subtitle,
      _ => 'Playlist',
    };

/// Cover of an album / playlist from Recently played.
class PlayContextArt extends StatelessWidget {
  const PlayContextArt(this.c, {super.key, required this.size, required this.radius});
  final PlayContext c;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    if (c.kind == 'liked') {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(gradient: likedGradient, borderRadius: BorderRadius.circular(radius)),
        child: Icon(Icons.favorite_rounded, color: Colors.white, size: size * 0.4),
      );
    }
    if (c.kind == 'playlist') {
      final pl = context.watch<UserLibrary>().playlists.where((p) => p.id == c.playlistId).firstOrNull;
      if (pl != null) return PlaylistCover(playlist: pl, size: size, radius: radius);
    }
    final lib = context.read<LibraryService>();
    final first = c.trackIds.isEmpty ? null : lib.byId(c.trackIds.first);
    return Artwork(
      track: first,
      bytes: first?.artBytes,
      url: c.artUrl ?? first?.artUrl,
      size: size,
      radius: radius,
      icon: c.kind == 'album' ? Icons.album_rounded : Icons.queue_music_rounded,
    );
  }
}

/// Opens an album / playlist from Recently played.
void openPlayContext(BuildContext context, PlayContext c) {
  switch (c.kind) {
    case 'liked':
      openLikedSongs(context);
    case 'playlist':
      final pl = context.read<UserLibrary>().playlists.where((p) => p.id == c.playlistId).firstOrNull;
      if (pl == null) {
        toast(context, tr('This playlist was deleted'));
        return;
      }
      Navigator.push(context, MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl)));
    default:
      final lib = context.read<LibraryService>();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CollectionPage(
            title: c.title,
            subtitle: c.subtitle,
            artUrl: c.artUrl,
            tracks: [for (final id in c.trackIds) ?lib.byId(id)],
            isAlbum: c.kind == 'album',
            pageUrl: c.pageUrl,
            playlistKey: c.playlistKey,
            icon: c.kind == 'album' ? Icons.album_rounded : Icons.queue_music_rounded,
          ),
        ),
      );
  }
}
