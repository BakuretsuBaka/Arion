import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/track.dart';
import '../../services/downloads.dart';
import '../../services/library.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/sharing.dart';
import '../../services/user_library.dart';
import '../../sources/source.dart';
import '../artist_page.dart';
import '../collection_page.dart';
import 'artwork.dart';

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
}

String likeMessage(BuildContext context, Track t, {required bool nowLiked}) {
  final offline = t.isDownloadable && context.read<SettingsService>().downloadLiked;
  if (nowLiked) return offline ? 'Added to Liked Songs — downloading' : 'Added to Liked Songs';
  return offline ? 'Removed from Liked Songs — download deleted' : 'Removed from Liked Songs';
}

class LikeButton extends StatelessWidget {
  const LikeButton({super.key, required this.track, this.size});
  final Track track;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final liked = user.isLiked(track);
    return IconButton(
      tooltip: liked ? 'Remove from Liked Songs' : 'Save to Liked Songs',
      iconSize: size,
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
        child: Icon(
          liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          key: ValueKey(liked),
          color: liked ? Theme.of(context).colorScheme.primary : null,
        ),
      ),
      onPressed: () {
        user.toggleLike(track);
        toast(context, likeMessage(context, track, nowLiked: !liked));
      },
    );
  }
}

Future<String?> askName(BuildContext context, {String title = 'New playlist', String initial = ''}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Playlist name'),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
      ],
    ),
  );
}

Future<void> showAddToPlaylist(BuildContext context, List<Track> tracks) async {
  final user = context.read<UserLibrary>();
  final messenger = ScaffoldMessenger.of(context);
  await showModalBottomSheet(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('Add to playlist', style: Theme.of(ctx).textTheme.titleLarge),
          ),
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.add_rounded)),
            title: const Text('New playlist'),
            onTap: () async {
              final name = await askName(ctx);
              if (name == null || name.trim().isEmpty) return;
              user.createPlaylist(name, tracks: tracks);
              if (ctx.mounted) Navigator.pop(ctx);
              messenger.showSnackBar(SnackBar(content: Text('Created “${name.trim()}”'), behavior: SnackBarBehavior.floating));
            },
          ),
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.favorite_rounded)),
            title: const Text('Liked Songs'),
            onTap: () {
              user.likeAll(tracks);
              Navigator.pop(ctx);
              messenger.showSnackBar(const SnackBar(content: Text('Added to Liked Songs'), behavior: SnackBarBehavior.floating));
            },
          ),
          for (final pl in user.playlists.reversed)
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.queue_music_rounded)),
              title: Text(pl.name),
              subtitle: Text(songCount(pl.trackIds.length)),
              onTap: () {
                var added = 0;
                for (final t in tracks) {
                  if (user.addToPlaylist(pl, t)) added++;
                }
                Navigator.pop(ctx);
                messenger.showSnackBar(SnackBar(
                  content: Text(added == 0 ? 'Already in “${pl.name}”' : 'Added to “${pl.name}”'),
                  behavior: SnackBarBehavior.floating,
                ));
              },
            ),
        ]),
      ),
    ),
  );
}

/// Opens the album a track belongs to: your library's version merged with the
/// full album from its source when available.
void openAlbumOf(BuildContext context, Track t) {
  final lib = context.read<LibraryService>();
  final local = lib.albums.where((a) => a.tracks.first.albumKey == t.albumKey).firstOrNull;
  final loader = fullAlbumLoader(context.read<List<OnlineSource>>(), t);
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => CollectionPage(
        title: t.album,
        subtitle: t.artist,
        artBytes: local?.artBytes ?? t.artBytes,
        artUrl: local?.artUrl ?? t.artUrl,
        tracks: loader == null ? (local?.tracks ?? [t]) : null,
        loader: loader,
        isAlbum: true,
      ),
    ),
  );
}

/// Opens the (first) artist of [t]: the online artist page when a source has
/// that exact artist, otherwise their songs in your library.
Future<void> openArtistOf(BuildContext context, Track t) async {
  final name = t.artist.split(RegExp(r',|&| feat\.? | ft\.? ')).first.trim();
  final sources = context.read<List<OnlineSource>>();
  final lib = context.read<LibraryService>();
  final nav = Navigator.of(context);
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
  for (final s in sources.where((s) => s.streamable)) {
    try {
      final hits = await s.searchArtists(name);
      final hit = hits.where((a) => norm(a.title) == norm(name)).firstOrNull;
      if (hit != null) {
        nav.push(MaterialPageRoute(builder: (_) => ArtistPage(artist: hit, source: s)));
        return;
      }
    } catch (_) {
      // try the next source
    }
  }
  final local = lib.artists.where((a) => norm(a.name) == norm(name)).firstOrNull;
  nav.push(MaterialPageRoute(
    builder: (_) => CollectionPage(
      title: name,
      subtitle: 'Artist',
      tracks: local?.tracks ?? [t],
      artBytes: local?.artBytes ?? t.artBytes,
      artUrl: local?.artUrl ?? t.artUrl,
      artistName: name,
      icon: Icons.person_rounded,
    ),
  ));
}

Future<void> showTrackActions(BuildContext context, Track track, {Playlist? playlist}) async {
  final player = context.read<PlayerService>();
  final user = context.read<UserLibrary>();
  final liked = user.isLiked(track);
  final downloaded = user.downloadedPath(track) != null;
  await showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) {
      void go(VoidCallback f) {
        Navigator.pop(ctx);
        f();
      }

      return SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: Artwork(bytes: track.artBytes, url: track.artUrl, size: 52, radius: 10),
              title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${track.artist} • ${track.origin.label}', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const Divider(),
            if (track.isPlayable)
              ListTile(
                leading: Icon(liked ? Icons.favorite_rounded : Icons.favorite_border_rounded),
                title: Text(liked ? 'Remove from Liked Songs' : 'Save to Liked Songs'),
                onTap: () => go(() {
                  user.toggleLike(track);
                  toast(context, likeMessage(context, track, nowLiked: !liked));
                }),
              ),
            if (track.isPlayable)
              ListTile(
                leading: const Icon(Icons.playlist_add_rounded),
                title: const Text('Add to playlist'),
                onTap: () => go(() => showAddToPlaylist(context, [track])),
              ),
            if (playlist != null)
              ListTile(
                leading: const Icon(Icons.playlist_remove_rounded),
                title: Text('Remove from “${playlist.name}”'),
                onTap: () => go(() => user.removeFromPlaylist(playlist, track.id)),
              ),
            if (track.isPlayable)
              ListTile(
                leading: const Icon(Icons.queue_play_next_rounded),
                title: const Text('Play next'),
                onTap: () => go(() {
                  player.addToQueue(user.resolve(track), next: true);
                  toast(context, '“${track.title}” plays next');
                }),
              ),
            if (track.isPlayable)
              ListTile(
                leading: const Icon(Icons.add_to_queue_rounded),
                title: const Text('Add to queue'),
                onTap: () => go(() {
                  player.addToQueue(user.resolve(track));
                  toast(context, 'Added to queue');
                }),
              ),
            if (track.isDownloadable && !downloaded)
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text(liked ? 'Download' : 'Download (saves to Liked Songs)'),
                onTap: () => go(() {
                  if (liked) {
                    context.read<DownloadService>().download(track, context.read<SettingsService>().downloadFolder);
                  } else {
                    user.like(track);
                  }
                  toast(context, 'Downloading “${track.title}”…');
                }),
              ),
            if (track.album != 'Unknown album')
              ListTile(
                leading: const Icon(Icons.album_rounded),
                title: const Text('Go to album'),
                onTap: () => go(() => openAlbumOf(context, track)),
              ),
            if (track.artist != 'Unknown artist')
              ListTile(
                leading: const Icon(Icons.person_rounded),
                title: const Text('Go to artist'),
                onTap: () => go(() => openArtistOf(context, track)),
              ),
            if (songLink(track) != null)
              ListTile(
                leading: Icon(isPhone ? Icons.share_rounded : Icons.link_rounded),
                title: Text(isPhone ? 'Share' : 'Copy song link'),
                onTap: () => go(() => shareSong(context, track)),
              ),
            if (track.pageUrl != null && !track.isPlayable)
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded),
                title: Text('Open on ${track.origin.label}'),
                onTap: () => go(() => launchUrl(Uri.parse(track.pageUrl!), mode: LaunchMode.externalApplication)),
              ),
          ]),
        ),
      );
    },
  );
}

/// Shuffle + the big round play button Spotify puts on albums and playlists.
/// Spotify's shuffle toggle + big round play button. Shuffle is the
/// player's shuffle mode (accent colour when on); play follows it.
class PlayRow extends StatelessWidget {
  const PlayRow({super.key, required this.onPlay});
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final on = player.shuffle;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: on ? 'Disable shuffle' : 'Enable shuffle',
        iconSize: 28,
        onPressed: player.toggleShuffle,
        icon: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.shuffle_rounded, color: on ? scheme.primary : scheme.onSurfaceVariant),
          // Spotify's little dot under an active shuffle.
          Container(
            width: 4,
            height: 4,
            decoration: BoxDecoration(shape: BoxShape.circle, color: on ? scheme.primary : Colors.transparent),
          ),
        ]),
      ),
      const SizedBox(width: 8),
      SizedBox(
        width: 56,
        height: 56,
        child: Tooltip(
          message: 'Play',
          child: FilledButton(
            style: FilledButton.styleFrom(
              shape: const CircleBorder(),
              padding: EdgeInsets.zero,
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
            ),
            onPressed: onPlay,
            child: const Icon(Icons.play_arrow_rounded, size: 34),
          ),
        ),
      ),
    ]);
  }
}

/// Spotify's round download button: outlined arrow when off, progress
/// while downloading, a filled check when everything is on the device.
class DownloadButton extends StatelessWidget {
  const DownloadButton({super.key, required this.on, required this.done, required this.total, required this.onPressed,
      this.offTooltip = 'Download'});
  final bool on;
  final int done;
  final int total;
  final VoidCallback onPressed;
  final String offTooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = on && done < total;
    return IconButton(
      tooltip: on ? (busy ? 'Downloading $done/$total' : 'Downloaded') : offTooltip,
      icon: Icon(
          on ? (busy ? Icons.downloading_rounded : Icons.download_done_rounded) : Icons.download_for_offline_outlined,
          color: on ? scheme.primary : null),
      onPressed: onPressed,
    );
  }
}

/// Phones share through the system share sheet; desktops copy the link.
bool get isPhone => Platform.isAndroid || Platform.isIOS;
