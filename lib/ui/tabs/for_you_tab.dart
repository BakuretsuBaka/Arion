import '../widgets/card_menu.dart';
import '../widgets/file_drop.dart';
import '../widgets/reload.dart';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../podcast_pages.dart';

import '../../services/library.dart';
import '../../services/recap_season.dart';
import '../recap_art.dart';
import '../recap_page.dart';
import '../../sources/source.dart';
import '../../services/links.dart' show songsAt;
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../core/play_context.dart';
import '../../core/track.dart';
import '../../services/user_library.dart' show UserLibrary;
import '../collection_page.dart';
import '../playlist_actions.dart';
import '../playlist_page.dart';
import 'library_tab.dart' show likedGradient, openLikedSongs;
import '../widgets/track_actions.dart'
    show openAlbumOf, showSelectionMenu, showTrackActions, showTrackMenuAt, toast;
import '../widgets/artwork.dart';
import '../widgets/open_once.dart';
import 'discover_shelves.dart';
import 'empty_library.dart';
import '../../l10n/tr.dart';
import '../widgets/pointer_popup.dart';
import '../widgets/tab_shell.dart';

class ForYouTab extends StatefulWidget {
  const ForYouTab({super.key, required this.offline, required this.onGoOnline});
  final bool offline;
  final VoidCallback onGoOnline;

  @override
  State<ForYouTab> createState() => _ForYouTabState();
}

class _ForYouTabState extends State<ForYouTab> {
  Widget? _visiblePage;
  (LibraryService, int, int, String)? _suggestionsKey;
  List<Track> _recentlyAdded = const [];
  List<Album> _albums = const [];
  List<Artist> _artists = const [];

  @override
  void didUpdateWidget(covariant ForYouTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.offline != oldWidget.offline) _visiblePage = null;
  }

  void _updateSuggestions(LibraryService library, int revision, String blocked) {
    final day = DateTime.now().day;
    final key = (library, revision, day, blocked);
    if (key == _suggestionsKey) return;
    final random = Random(day);
    final user = context.read<UserLibrary>();
    _recentlyAdded = library.sorted(SongSort.recentlyAdded).take(12).toList();
    _albums = (library.albums.where((a) => !a.isSingle && !user.blocksCredit(a.artist)).toList()..shuffle(random)).take(6).toList();
    _artists = (library.artists.where((a) => !user.isBlocked(a.name)).toList()..shuffle(random)).take(10).toList();
    _suggestionsKey = key;
  }

  @override
  Widget build(BuildContext context) {
    if (!TickerMode.valuesOf(context).enabled && _visiblePage != null) return _visiblePage!;
    return _visiblePage = Reloadable(onReload: () => rescanLibrary(context), child: _buildPage(context));
  }

  Widget _buildPage(BuildContext context) {
    final revision = context.select(
      (LibraryService library) => library.metadataRevision,
    );
    final lib = context.read<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final history = context.select((UserLibrary user) => user.recent);
    final items = [
      for (final r in history)
        if (r.track case final t?) RecentItem.song(lib.byId(t.id) ?? t) else r,
    ];
    // Songs played on their own, for playing them as a queue.
    final played = [for (final r in items) ?r.track];
    final empty = lib.tracks.isEmpty && items.isEmpty;
    final episodes = widget.offline && empty && context.select((UserLibrary user) => user.downloadedEpisodes.isNotEmpty) &&
        context.select((SettingsService s) => s.podcasts);
    if (empty && widget.offline && !episodes) {
      return EmptyLibrary(onGoOnline: widget.onGoOnline);
    }

    _updateSuggestions(lib, revision, context.select((UserLibrary user) => user.blockedArtists.join('\n')));
    final recent = _recentlyAdded;
    final albums = _albums;
    final artists = _artists;

    Widget heading(String s) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Text(
          s,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        return CustomScrollView(
          slivers: [
            if (empty && !episodes)
              SliverToBoxAdapter(
                child: EmptyLibrary(onGoOnline: widget.onGoOnline),
              )
            else if (!empty)
              _QuickTiles(
                items: items,
                played: played,
                columns: constraints.maxWidth >= 900 ? 4 : 2,
              ),
            // Right under the shortcuts, like Spotify: further down nobody finds it.
            PodcastShelves(offline: widget.offline),
            if (items.isNotEmpty) ...[
              heading(tr('Recently played')),
              _HomeShelf(
                section: 'recently-played',
                height: 196,
                cardWidth: 140,
                spacing: 14,
                itemCount: items.length,
                itemBuilder: (context, i) {
                  if (items[i].context case final c?) {
                    return _dropSpot(context, c, SizedBox(
                      width: 140,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => openPlayContext(context, c),
                        onSecondaryTapUp: (d) => showPlayContextMenu(context, c, d.globalPosition),
                        onLongPress: () => showPlayContextMenu(context, c, null),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            PlayContextArt(c, size: 140, radius: 16),
                            const SizedBox(height: 8),
                            Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              playContextSubtitle(c),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ));
                  }
                  final t = items[i].track!;
                  return _SongCard(
                    t,
                    onTap: () => player.playQueue(
                      played,
                      start: played.indexOf(t),
                      from: tr('Recently played'),
                    ),
                  );
                },
              ),
            ],
            if (recent.isNotEmpty) heading(tr('Recently added')),
            if (recent.isNotEmpty)
              _HomeShelf(
              section: 'recently-added',
              height: 196,
              cardWidth: 140,
              spacing: 14,
              itemCount: recent.length,
              itemBuilder: (context, i) => _SongCard(
                recent[i],
                onTap: () => player.playQueue(
                  recent,
                  start: i,
                  from: tr('Recently added'),
                ),
              ),
            ),
            if (albums.isNotEmpty) heading(tr('Suggested albums')),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                ),
                itemCount: albums.length,
                itemBuilder: (context, i) => InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onLongPress: () => _albumCard(albums[i]).showMenu(context),
                  onSecondaryTapUp: (d) => _albumCard(albums[i]).showMenu(context, at: d.globalPosition),
                  onTap: () {
                    // Online, the whole album where its source has it, not
                    // only your songs of it.
                    if (!widget.offline) {
                      final sources = context.read<List<OnlineSource>?>() ?? const <OnlineSource>[];
                      final known = albums[i].tracks.where((t) => fullAlbumLoader(sources, t) != null).firstOrNull;
                      if (known != null) return openAlbumOf(context, known);
                    }
                    openOnce(
                      Navigator.of(context),
                      albumPageKey(albums[i].tracks.first.albumKey),
                      (_) => CollectionPage(
                          title: albums[i].name,
                          subtitle: albums[i].artist,
                          tracks: albums[i].tracks,
                          artBytes: albums[i].artBytes,
                          artPath: albums[i].artPath,
                          artUrl: albums[i].artUrl,
                          isAlbum: true,
                      ),
                    );
                  },
                  child: Artwork(
                    file: albums[i].artPath,
                    bytes: albums[i].artBytes,
                    url: albums[i].artUrl,
                    radius: 16,
                    icon: Icons.album_rounded,
                  ),
                ),
              ),
            ),
            if (artists.isNotEmpty) heading(tr('Suggested artists')),
            if (artists.isNotEmpty)
              _HomeShelf(
              section: 'suggested-artists',
              height: 130,
              cardWidth: 96,
              spacing: 16,
              itemCount: artists.length,
              itemBuilder: (context, i) => InkWell(
                borderRadius: BorderRadius.circular(48),
                onLongPress: () => _artistMenu(context, artists[i]),
                onSecondaryTapUp: (d) => _artistMenu(context, artists[i], d.globalPosition),
                onTap: () => openOnce(
                  Navigator.of(context),
                  artistPageKey(artists[i].name),
                  (_) => CollectionPage(
                      title: artists[i].name,
                      subtitle: tr('{0} albums', [artists[i].albumCount]),
                      tracks: artists[i].tracks,
                      artBytes: artists[i].artBytes,
                      artPath: artists[i].artPath,
                      artUrl: artists[i].artUrl,
                      artistName: artists[i].name,
                      icon: Icons.person_rounded,
                  ),
                ),
                child: SizedBox(
                  width: 96,
                  child: Column(
                    children: [
                      ArtistArtwork(
                        name: artists[i].name,
                        file: artists[i].artPath,
                        bytes: artists[i].artBytes,
                        url: artists[i].artUrl,
                        tracks: artists[i].tracks,
                        size: 96,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        artists[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!widget.offline) const DiscoverShelves(key: ValueKey('discover')),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        );
      },
    );
  }
}

CardCollection _albumCard(Album a) => CardCollection(
  title: a.name,
  subtitle: a.artist,
  isAlbum: true,
  tracks: a.tracks,
  leading: Artwork(file: a.artPath, bytes: a.artBytes, url: a.artUrl, size: 48, radius: 6, icon: Icons.album_rounded),
);

Future<void> _artistMenu(BuildContext context, Artist a, [Offset? at]) => showArtistCardMenu(
  context,
  a.name,
  at: at,
  tracks: a.tracks,
  leading: ArtistArtwork(name: a.name, file: a.artPath, bytes: a.artBytes, url: a.artUrl, tracks: a.tracks, size: 48),
);

/// A square cover with the title and artist under it.
class _SongCard extends StatelessWidget {
  const _SongCard(this.track, {required this.onTap});
  final Track track;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 140,
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      onLongPress: () => showTrackActions(context, track),
      onSecondaryTapUp: (d) => showTrackMenuAt(context, track, d.globalPosition),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Artwork(track: track, bytes: track.artBytes, url: track.artUrl, size: 140, radius: 16),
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
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
          ),
        ],
      ),
    ),
  );
}

class _HomeShelf extends StatelessWidget {
  const _HomeShelf({
    required this.section,
    required this.height,
    required this.cardWidth,
    required this.spacing,
    required this.itemCount,
    required this.itemBuilder,
  });

  final String section;
  final double height;
  final double cardWidth;
  final double spacing;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) => SliverFixedExtentList.builder(
    itemExtent: height,
    itemCount: 1,
    itemBuilder: (_, _) => ListView.builder(
      key: PageStorageKey(section),
      padding: EdgeInsetsDirectional.only(start: 16, end: 16 - spacing),
      scrollDirection: Axis.horizontal,
      itemExtent: cardWidth + spacing,
      itemCount: itemCount,
      itemBuilder: (context, index) => Padding(
        padding: EdgeInsetsDirectional.only(end: spacing),
        child: itemBuilder(context, index),
      ),
    ),
  );
}

/// Spotify's shortcut grid at the top of Home: Liked Songs, your playlists
/// and what you played last, two per row (four on wide windows).
class _QuickTiles extends StatelessWidget {
  const _QuickTiles({
    required this.items,
    required this.played,
    required this.columns,
  });
  final List<RecentItem> items;
  final List<Track> played;
  final int columns;

  @override
  Widget build(BuildContext context) {
    // In the recap's season the second box is the recap's, then, once you have been
    // through it, the year's Top Songs'.
    final season = context.watch<RecapSeason?>();
    final year = season?.year;
    final top = season != null && season.done ? season.topSongs?.id : null;
    final playlists = context.select(
      (UserLibrary user) => [
        for (final playlist in [
          ...user.playlists.where((p) => p.id == top),
          ...user.playlists.reversed.where((p) => p.id != top).take(3),
        ])
          (playlist, playlist.name, playlist.cover),
      ],
    );
    final player = context.read<PlayerService>();
    final tiles = <Widget>[
      FileDrop.liked(child: _QuickTile(
        title: tr('Liked Songs'),
        art: Container(
          decoration: const BoxDecoration(gradient: likedGradient),
          child: const Icon(
            Icons.favorite_rounded,
            color: Colors.white,
            size: 22,
          ),
        ),
        onTap: () => openLikedSongs(context),
      )),
      if (year != null && !season!.done)
        _QuickTile(
          title: tr('Yearly Recap'),
          art: CustomPaint(painter: TopSongsArt(year, const [9, 7, 8, 5, 6, 3], title: false)),
          onTap: () => wholeScreen(context).push(MaterialPageRoute(builder: (_) => const RecapPage())),
        ),
      for (final (pl, name, _) in playlists)
        FileDrop.playlist(pl, child: _QuickTile(
          title: name,
          art: PlaylistCover(playlist: pl, size: 56, radius: 0),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl)),
          ),
          onMenu: () => showPlaylistMenu(context, pl),
          onMenuAt: (p) => showPlaylistMenu(context, pl, at: p),
        )),
    ];
    final shown = {
      'liked',
      for (final (pl, _, _) in playlists) 'playlist:${pl.id}',
    };
    for (final r in items) {
      if (tiles.length >= 8) break;
      if (r.context case final c?) {
        if (!shown.add(c.key)) continue;
        tiles.add(
          _dropSpot(context, c, _QuickTile(
            title: c.title,
            art: PlayContextArt(c, size: 56, radius: 0),
            onTap: () => openPlayContext(context, c),
            onMenuAt: (p) => showPlayContextMenu(context, c, p),
            onMenu: () => showPlayContextMenu(context, c, null),
          )),
        );
        continue;
      }
      final t = r.track!;
      tiles.add(
        _QuickTile(
          title: t.title,
          art: Artwork(
            track: t,
            bytes: t.artBytes,
            url: t.artUrl,
            size: 56,
            radius: 0,
          ),
          trackId: t.id,
          onTap: () => player.playQueue(
            played,
            start: played.indexOf(t),
            from: tr('Recently played'),
          ),
          onMenu: () => showTrackActions(context, t),
          onMenuAt: (p) => showTrackMenuAt(context, t, p),
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      sliver: SliverGrid.list(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          mainAxisExtent: 56,
        ),
        children: tiles,
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({
    required this.title,
    required this.art,
    required this.onTap,
    this.onMenu,
    this.onMenuAt,
    this.trackId,
  });
  final String title;
  final Widget art;
  final VoidCallback onTap;
  final VoidCallback? onMenu;

  /// Right-click: a pop-up at the pointer; falls back to [onMenu].
  final void Function(Offset)? onMenuAt;
  final String? trackId;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final playing =
        trackId != null &&
        context.select((PlayerService player) => player.current?.id == trackId);
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: coverCorners(context, 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTapUp: onMenuAt != null
            ? (d) => onMenuAt!(d.globalPosition)
            : onMenu == null
            ? null
            : (_) => onMenu!(),
        child: Row(
          children: [
            SizedBox(width: 56, height: 56, child: art),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: playing ? scheme.primary : null,
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}

/// [child], taking dropped files when it stands for Liked Songs or a playlist.
Widget _dropSpot(BuildContext context, PlayContext c, Widget child) {
  if (c.kind == 'liked') return FileDrop.liked(child: child);
  final playlist = c.kind == 'playlist' ? context.read<UserLibrary>().playlists.where((p) => p.id == c.playlistId).firstOrNull : null;
  return playlist == null ? child : FileDrop.playlist(playlist, child: child);
}

/// The menu of an album or playlist picked from Recently played: a playlist's
/// own, else what can be done with its songs. [position] is where it was
/// right-clicked; a long press gives none.
void showPlayContextMenu(BuildContext context, PlayContext c, Offset? position) {
  final user = context.read<UserLibrary>();
  if (c.kind == 'playlist') {
    final pl = user.playlists.where((p) => p.id == c.playlistId).firstOrNull;
    pl == null ? toast(context, tr('This playlist was deleted')) : showPlaylistMenu(context, pl, at: position);
    return;
  }
  final library = context.read<LibraryService>();
  final ids = c.kind == 'liked' ? user.likedIds : c.trackIds;
  final tracks = [for (final id in ids) ?(library.byId(id) ?? user.stored(id))];
  if (tracks.isEmpty) {
    toast(context, tr('No songs found'));
    return;
  }
  final page = c.pageUrl ?? c.playlistKey;
  final sources = context.read<List<OnlineSource>?>();
  // A long list is only kept in part here: its page has all of it.
  final whole = (c.trackIds.length < PlayContext.mostKept && tracks.length >= c.trackIds.length) || page == null || sources == null;
  showSelectionMenu(context, tracks, position ?? pointerSpot(context), also: c.kind != 'album' && page == null
      ? const []
      : CardCollection(
          title: c.title,
          subtitle: c.subtitle,
          isAlbum: c.kind == 'album',
          tracks: whole ? tracks : null,
          load: whole ? null : () => songsAt(sources, page),
          pageUrl: c.pageUrl,
          playlistKey: c.kind == 'album' ? null : c.playlistKey,
        ).actions(context, songs: false));
}

/// "Playlist", "Album • Artist", like Spotify's Recently played.
String playContextSubtitle(PlayContext c) => switch (c.kind) {
  'album' => [tr('Album'), if (c.subtitle.isNotEmpty) c.subtitle].join(' • '),
  'online' => c.subtitle.isEmpty ? tr('Playlist') : c.subtitle,
  _ => tr('Playlist'),
};

/// Cover of an album / playlist from Recently played.
class PlayContextArt extends StatelessWidget {
  const PlayContextArt(
    this.c, {
    super.key,
    required this.size,
    required this.radius,
  });
  final PlayContext c;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    if (c.kind == 'liked') {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: likedGradient,
          borderRadius: coverCorners(context, radius),
        ),
        child: Icon(
          Icons.favorite_rounded,
          color: Colors.white,
          size: size * 0.4,
        ),
      );
    }
    if (c.kind == 'playlist') {
      final pl = context
          .watch<UserLibrary>()
          .playlists
          .where((p) => p.id == c.playlistId)
          .firstOrNull;
      if (pl != null) {
        return PlaylistCover(playlist: pl, size: size, radius: radius);
      }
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
      final pl = context
          .read<UserLibrary>()
          .playlists
          .where((p) => p.id == c.playlistId)
          .firstOrNull;
      if (pl == null) {
        toast(context, tr('This playlist was deleted'));
        return;
      }
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl)),
      );
    default:
      final lib = context.read<LibraryService>();
      final page = c.pageUrl ?? c.playlistKey;
      final sources = context.read<List<OnlineSource>?>();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CollectionPage(
            title: c.title,
            subtitle: c.subtitle,
            artUrl: c.artUrl,
            tracks: [for (final id in c.trackIds) ?lib.byId(id)],
            loader: c.trackIds.length < PlayContext.mostKept || page == null || sources == null ? null : () => songsAt(sources, page),
            isAlbum: c.kind == 'album',
            pageUrl: c.pageUrl,
            playlistKey: c.playlistKey,
            icon: c.kind == 'album'
                ? Icons.album_rounded
                : Icons.queue_music_rounded,
          ),
        ),
      );
  }
}
