import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/play_context.dart';
import '../core/track.dart';
import '../services/downloads.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import '../services/sharing.dart';
import '../sources/source.dart';
import 'playlist_actions.dart';
import 'widgets/artwork.dart';
import 'widgets/mini_player.dart';
import 'widgets/track_actions.dart';
import 'widgets/track_tile.dart';

/// Header + track list for albums, artists, Liked Songs and online collections.
class CollectionPage extends StatefulWidget {
  const CollectionPage({
    super.key,
    required this.title,
    required this.subtitle,
    this.tracks,
    this.loader,
    this.artBytes,
    this.artUrl,
    this.isAlbum = false,
    this.icon = Icons.album_rounded,
    this.gradient,
    this.isLikedSongs = false,
    this.artistName,
    this.pageUrl,
    this.playlistKey,
  });

  /// The collection's page on its site; shared as is (not as an Arion link).
  final String? pageUrl;

  /// Set for a playlist from an online source: the heart saves it as one of
  /// your playlists (like Spotify) instead of liking every song.
  final String? playlistKey;

  /// Set for an artist page: the header shows the artist's photo.
  final String? artistName;

  /// Liked Songs itself: no "save all" button (it would unlike everything).
  final bool isLikedSongs;

  final String title;
  final String subtitle;
  final List<Track>? tracks;
  final Future<List<Track>> Function()? loader;
  final Uint8List? artBytes;
  final String? artUrl;
  final bool isAlbum;
  final IconData icon;
  final Gradient? gradient;

  @override
  State<CollectionPage> createState() => _CollectionPageState();
}

class _CollectionPageState extends State<CollectionPage> {
  Future<List<Track>>? _future;

  /// For Recently played: Liked Songs, an album or an online playlist.
  PlayContext? _playContext(List<Track> tracks) {
    if (widget.isLikedSongs) return PlayContext.liked;
    if (!widget.isAlbum && widget.playlistKey == null) return null;
    return PlayContext.collection(
      title: widget.title,
      subtitle: widget.subtitle,
      isAlbum: widget.isAlbum,
      tracks: tracks,
      artUrl: widget.artUrl,
      pageUrl: widget.pageUrl,
      playlistKey: widget.playlistKey,
    );
  }

  /// What the heart saves on this page: an online playlist (as one of your
  /// playlists) or an album. Null elsewhere (Liked Songs, artists, mixes).
  String? _saveKey(List<Track> list) =>
      widget.playlistKey ?? (widget.isAlbum && list.isNotEmpty ? UserLibrary.albumSaveKey(list.first) : null);

  Playlist? _saved(UserLibrary user, String key) =>
      widget.playlistKey != null ? user.savedPlaylist(key) : user.savedAlbum(key);

  Playlist _save(UserLibrary user, List<Track> tracks) {
    if (widget.playlistKey == null) return user.saveAlbum(widget.title, tracks);
    final pl = user.createPlaylist(widget.title, tracks: tracks, savedFrom: widget.playlistKey);
    if (widget.subtitle.isNotEmpty) user.setPlaylistDetails(pl, name: pl.name, description: widget.subtitle);
    return pl;
  }

  /// The heart, like Spotify: saves the album / playlist to your library
  /// without downloading it, or removes it again.
  Future<void> _toggleSaved(String key, List<Track> tracks) async {
    final user = context.read<UserLibrary>();
    final saved = _saved(user, key);
    if (saved == null) {
      _save(user, tracks);
      toast(context, widget.playlistKey != null ? 'Saved to your playlists' : 'Saved to your library');
      return;
    }
    if (widget.playlistKey != null) {
      await confirmDeletePlaylist(context, saved);
      return;
    }
    if (user.isOffline(saved)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remove from your library?'),
          content: const Text('Its downloaded songs that aren’t liked or in an offline playlist will be deleted from this device.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
          ],
        ),
      );
      if (ok != true) return;
    }
    user.removeSavedAlbum(saved);
    if (mounted) toast(context, 'Removed from your library');
  }

  /// The download button: downloading also saves, like Spotify.
  Future<void> _toggleDownload(String key, List<Track> tracks) async {
    final user = context.read<UserLibrary>();
    final saved = _saved(user, key) ?? _save(user, tracks);
    await setPlaylistOffline(context, saved, !user.isOffline(saved));
  }

  @override
  void initState() {
    super.initState();
    if (widget.loader != null) _future = widget.loader!();
  }

  /// For a library album that came from an online source, fetch the complete album.
  void _loadFullAlbum(Track ref) {
    final loader = fullAlbumLoader(context.read<List<OnlineSource>>(), ref);
    if (loader == null) return;
    setState(() => _future = loader());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: const MiniPlayer(),
      body: _future == null
          ? _body(context, widget.tracks ?? const [])
          : FutureBuilder<List<Track>>(
              future: _future,
              builder: (context, snap) {
                if (snap.hasError) return Center(child: Text('Could not load: ${snap.error}'));
                if (!snap.hasData) return _body(context, const [], loading: true);
                return _body(context, snap.data!);
              },
            ),
    );
  }

  Widget _body(BuildContext context, List<Track> list, {bool loading = false}) {
    final player = context.read<PlayerService>();
    final user = context.watch<UserLibrary>();
    final scheme = Theme.of(context).colorScheme;
    final playable = list.where((t) => t.isPlayable).toList();
    final downloadable = playable.where((t) => t.isDownloadable && user.downloadedPath(t) == null).toList();
    final allSaved = playable.isNotEmpty && playable.every(user.isLiked);
    final fullAlbumRef = widget.isAlbum && _future == null
        ? list.where((t) => fullAlbumLoader(context.read<List<OnlineSource>>(), t) != null).firstOrNull
        : null;
    final saveKey = _saveKey(list);
    final saved = saveKey == null ? null : _saved(user, saveKey);
    final totalDuration = list.fold<Duration>(Duration.zero, (a, t) => a + (t.duration ?? Duration.zero));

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
                widget.gradient != null
                    ? Container(
                        width: 180,
                        height: 180,
                        decoration: BoxDecoration(gradient: widget.gradient, borderRadius: BorderRadius.circular(20)),
                        child: Icon(widget.icon, size: 72, color: Colors.white),
                      )
                    : widget.artistName != null
                        ? ArtistArtwork(name: widget.artistName!, bytes: widget.artBytes, url: widget.artUrl, size: 180)
                        : Artwork(bytes: widget.artBytes, url: widget.artUrl, size: 180, radius: 20, icon: widget.icon),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.title,
                          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      Text(
                        [widget.subtitle, if (!loading) songCount(list.length), if (totalDuration > Duration.zero) formatDuration(totalDuration)]
                            .where((s) => s.isNotEmpty)
                            .join(' • '),
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        // Spotify's action row: actions on the left, shuffle + big round play on the right.
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 20, 8),
            child: Row(children: [
              Expanded(
                child: Wrap(spacing: 0, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  if (saveKey != null && playable.isNotEmpty)
                    IconButton(
                      tooltip: saved != null
                          ? (widget.playlistKey != null ? 'Remove from your playlists' : 'Remove from your library')
                          : (widget.playlistKey != null ? 'Save to your playlists' : 'Save to your library'),
                      icon: Icon(saved != null ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                          color: saved != null ? scheme.primary : null),
                      onPressed: () => _toggleSaved(saveKey, playable),
                    )
                  else if (playable.isNotEmpty && !widget.isLikedSongs)
                    IconButton(
                      tooltip: allSaved ? 'Saved to your library' : 'Save all to your library',
                      icon: Icon(allSaved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                          color: allSaved ? scheme.primary : null),
                      onPressed: () {
                        if (allSaved) {
                          user.unlikeAll(playable);
                          toast(context, 'Removed from your library');
                        } else {
                          user.likeAll(playable);
                          toast(context, 'Saved ${playable.length} songs to your library');
                        }
                      },
                    ),
                  if (playable.isNotEmpty)
                    IconButton(
                      tooltip: 'Add to queue',
                      icon: const Icon(Icons.queue_music_rounded),
                      onPressed: () {
                        player.addAllToQueue(playable);
                        toast(context, 'Added ${songCount(playable.length)} to the queue');
                      },
                    ),
                  if (playable.isNotEmpty)
                    IconButton(
                      tooltip: 'Add all to playlist',
                      icon: const Icon(Icons.playlist_add_rounded),
                      onPressed: () => showAddToPlaylist(context, playable),
                    ),
                  if (saveKey != null && playable.any((t) => t.isDownloadable))
                    Builder(builder: (context) {
                      final on = saved != null && user.isOffline(saved);
                      final (done, total) = saved == null ? (0, 0) : user.offlineProgress(saved);
                      return IconButton(
                        tooltip: on ? (done < total ? 'Downloading $done/$total' : 'Downloaded') : 'Download',
                        icon: Icon(
                            on
                                ? (done < total ? Icons.downloading_rounded : Icons.download_done_rounded)
                                : Icons.download_for_offline_outlined,
                            color: on ? scheme.primary : null),
                        onPressed: () => _toggleDownload(saveKey, playable),
                      );
                    })
                  else if (widget.isLikedSongs && playable.any((t) => t.isDownloadable))
                    Builder(builder: (context) {
                      final on = context.watch<SettingsService>().downloadLiked;
                      final all = playable.where((t) => t.isDownloadable).toList();
                      final done = all.where((t) => user.downloadedPath(t) != null).length;
                      return IconButton(
                        tooltip: on
                            ? (done < all.length ? 'Downloading $done/${all.length}' : 'Downloaded')
                            : 'Download Liked Songs',
                        icon: Icon(
                            on
                                ? (done < all.length ? Icons.downloading_rounded : Icons.download_done_rounded)
                                : Icons.download_for_offline_outlined,
                            color: on ? scheme.primary : null),
                        onPressed: () => setLikedDownloads(context, !on),
                      );
                    })
                  else if (downloadable.isNotEmpty)
                    IconButton(
                      tooltip: 'Download all',
                      icon: const Icon(Icons.download_rounded),
                      onPressed: () {
                        final folder = context.read<SettingsService>().downloadFolder;
                        final dl = context.read<DownloadService>();
                        final liked = downloadable.where(user.isLiked).toList();
                        for (final t in liked) {
                          dl.download(t, folder);
                        }
                        user.likeAll(downloadable); // downloads the rest
                        toast(context, 'Downloading ${downloadable.length} songs to Liked Songs');
                      },
                    ),
                  if (widget.pageUrl != null)
                    IconButton(
                      tooltip: isPhone ? 'Share' : 'Copy link',
                      icon: Icon(isPhone ? Icons.share_rounded : Icons.link_rounded),
                      onPressed: () => shareText(context, widget.pageUrl!,
                          copied: widget.isAlbum ? 'Album link copied' : 'Link copied'),
                    ),
                  if (fullAlbumRef != null)
                    TextButton.icon(
                      onPressed: () => _loadFullAlbum(fullAlbumRef),
                      icon: const Icon(Icons.library_add_rounded),
                      label: const Text('Show full album'),
                    ),
                ]),
              ),
              PlayRow(
                onPlay: playable.isEmpty ? null : () => player.playQueue(playable, from: widget.title, context: _playContext(playable)),
              ),
            ]),
          ),
        ),
        if (list.isEmpty && !loading)
          const SliverFillRemaining(hasScrollBody: false, child: Center(child: Text('Nothing here yet'))),
        SliverList.builder(
          itemCount: list.length,
          itemBuilder: (context, i) => TrackTile(
            track: list[i],
            showAlbum: !widget.isAlbum,
            onTap: list[i].isPlayable ? () => player.playQueue(playable, start: playable.indexOf(list[i]), from: widget.title, context: _playContext(playable)) : null,
          ),
        ),
        if (loading)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 12),
                // Some sources (the KHInsider mirror) fetch an album on demand the first time.
                Text('Loading songs…', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ]),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}
