import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/album_artists.dart';
import '../../core/errors.dart';
import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/page_share.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/song_code.dart';
import '../../services/songlink.dart';
import '../../services/user_library.dart';
import '../../sources/soundcloud.dart';
import '../../sources/source.dart';
import '../playlist_actions.dart';
import '../song_code_dialog.dart';
import 'artist_menu.dart';
import 'artwork.dart';
import 'track_actions.dart';

/// Takes a saved album out of your library, after asking when its downloads
/// go with it. Says whether it did.
Future<bool> removeSavedAlbum(BuildContext context, Playlist saved) async {
  final user = context.read<UserLibrary>();
  if (user.isOffline(saved)) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Remove from your library?')),
        content: Text(tr('Its downloaded songs that aren’t liked or in an offline playlist will be deleted from this device.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (ok != true) return false;
  }
  user.removeSavedAlbum(saved);
  if (context.mounted) toast(context, tr('Removed from your library'));
  return true;
}

/// Saves an online playlist to yours.
Playlist saveOnlinePlaylist(UserLibrary user, String key, String title, String subtitle, List<Track> tracks) {
  final pl = user.createPlaylist(title, tracks: tracks, savedFrom: key);
  if (subtitle.isNotEmpty) user.setPlaylistDetails(pl, name: pl.name, description: subtitle);
  return pl;
}

/// An album or online playlist as its card knows it: what can be done with it
/// without opening its page. Its songs are loaded when one of these needs them.
class CardCollection {
  CardCollection({required this.title, required this.subtitle, required this.isAlbum, List<Track>? tracks, this.load, this.pageUrl, this.playlistKey, this.leading})
    : _tracks = tracks == null || tracks.isEmpty ? null : tracks;

  CardCollection.online(OnlineResult r, OnlineSource source)
    : this(
        title: r.title,
        subtitle: r.subtitle.isEmpty ? source.name : r.subtitle,
        isAlbum: r.collectionType == 'album',
        load: () => source.expand(r),
        pageUrl: r.pageUrl,
        playlistKey: r.collectionType == 'album' ? null : r.pageUrl ?? '${source.name}:${r.collectionId}',
        leading: Artwork(url: r.artUrl, size: 48, radius: 6, icon: r.collectionType == 'playlist' ? Icons.queue_music_rounded : Icons.album_rounded),
      );

  final String title, subtitle;
  final bool isAlbum;
  final String? pageUrl, playlistKey;
  final Widget? leading;
  final Future<List<Track>> Function()? load;
  List<Track>? _tracks;

  /// Runs [then] with its songs, or says why there are none.
  Future<void> _with(BuildContext context, void Function(List<Track> tracks) then) async {
    try {
      final tracks = _tracks ??= await load?.call() ?? const [];
      if (!context.mounted) return;
      tracks.isEmpty ? toast(context, tr('No songs found')) : then(tracks);
    } catch (e) {
      if (context.mounted) toast(context, tr('Could not load: {0}', [friendlyError(e)]));
    }
  }

  String? _codeFor(String? link, List<Track>? tracks) => pageCode(isAlbum ? CodeKind.album : CodeKind.playlist, title: title, subtitle: _by(tracks), link: link);
  String _by(List<Track>? tracks) => isAlbum ? (tracks == null ? null : albumArtists(tracks)) ?? tr('Album') : tr('Playlist');
  String? _link(List<Track> tracks) => SongLink.share(pageUrl ?? (isAlbum ? albumLink(tracks) : null));

  List<(IconData, String, VoidCallback)> actions(BuildContext context, {bool songs = true}) {
    final user = context.read<UserLibrary>();
    final player = context.read<PlayerService>();
    final known = _tracks;
    Playlist? saved(List<Track>? tracks) =>
        playlistKey != null ? user.savedPlaylist(playlistKey!) : tracks == null ? null : user.savedAlbum(UserLibrary.albumSaveKey(tracks.first));
    final here = saved(known);
    return [
      if (songs)
        (Icons.queue_music_rounded, tr('Add to queue'), () => _with(context, (tracks) {
          final playable = [for (final t in tracks) if (player.canPlay(t)) user.resolve(t)];
          if (playable.isEmpty) return toast(context, tr('No songs found'));
          player.addAllToQueue(playable);
          toast(context, tr('Added {0} to the queue', [songCountText(playable.length)]));
        })),
      if (isAlbum || playlistKey != null)
        if (here != null)
          (Icons.favorite_rounded, tr('Remove from your library'), () => isAlbum ? removeSavedAlbum(context, here) : confirmDeletePlaylist(context, here))
        else
          (Icons.favorite_border_rounded, tr('Save to your library'), () => _with(context, (tracks) {
            // Only its songs say which album it is.
            if (saved(tracks) != null) return toast(context, tr('Already in your library'));
            isAlbum ? user.saveAlbum(title, tracks) : saveOnlinePlaylist(user, playlistKey!, title, subtitle, tracks);
            toast(context, isAlbum ? tr('Saved to your library') : tr('Saved to your playlists'));
          })),
      if (songs) (Icons.playlist_add_rounded, tr('Add all to playlist'), () => _with(context, (tracks) => showAddToPlaylist(context, tracks))),
      if (isAlbum) (Icons.person_rounded, tr('Go to artist'), () => _with(context, (tracks) => openArtistOf(context, tracks.first))),
      (isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy link'), () => _with(context, (tracks) {
        final link = _link(tracks);
        // Without a page an album is still found by its name.
        sharePage(context, isAlbum ? CodeKind.album : CodeKind.playlist, title: title, subtitle: _by(tracks),
            link: link ?? (isAlbum ? _codeFor(null, tracks) : null), copied: isAlbum ? tr('Album link copied') : null);
      })),
      (Icons.qr_code_rounded, tr('Arion code'), () => _with(context, (tracks) => showPageCode(context, code: _codeFor(_link(tracks), tracks), title: title, subtitle: _by(tracks)))),
    ];
  }

  Future<void> showMenu(BuildContext context, {Offset? at}) => showActionsMenu(
    context,
    actions(context),
    at: at,
    leading: leading ?? const SizedBox(width: 48),
    title: title,
    subtitle: subtitle,
  );
}

/// The menu of an artist's card.
Future<void> showArtistCardMenu(BuildContext context, String name, {Offset? at, required Widget leading, OnlineResult? result, OnlineSource? source, List<Track> tracks = const []}) {
  final online = result != null && source != null;
  final menu = ArtistMenu(
    name: name,
    offline: context.read<SettingsService>().offlineMode,
    link: online ? artistLink(result, source.id) : null,
    songs: () async => tracks.isNotEmpty || !online ? tracks : (await source.artist(result)).topSongs,
    station: switch (source) {
      final SoundCloudSource s when online => () => s.accountStation(result.collectionId ?? ''),
      _ => null,
    },
  );
  return showActionsMenu(context, menu.actions(context), at: at, leading: leading, title: name, subtitle: tr('Artist'));
}
