import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/library.dart';
import '../../services/player.dart';
import '../../services/recent_item.dart';
import '../../services/settings.dart';
import '../../services/user_library.dart';
import '../../sources/source.dart';
import 'card_menu.dart';
import '../artist_page.dart';
import 'artwork.dart';
import 'explicit_badge.dart';
import 'open_once.dart';
import 'result_cards.dart';
import 'swipe_to_queue.dart';
import 'track_actions.dart';

/// One row of Recent searches, as Spotify has them: the cover, what it is, and
/// ✕ to take it off; a song also has its heart.
class RecentItemTile extends StatelessWidget {
  const RecentItemTile({super.key, required this.item});
  final RecentItem item;

  /// A kept song as it is now: your file as it was last scanned, or the song
  /// with your edits and download.
  static Track current(BuildContext context, Track kept) {
    final local = context.read<LibraryService?>()?.localTracks.where((t) => t.id == kept.id).firstOrNull;
    final user = context.read<UserLibrary?>();
    return user?.resolveForDisplay(local ?? kept) ?? local ?? kept;
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsService>();
    final scheme = Theme.of(context).colorScheme;
    final result = item.result;
    final kept = item.track;
    final track = kept == null ? null : current(context, kept);
    final source = context.read<List<OnlineSource>>().where((s) => s.id == item.source).firstOrNull;
    final artist = result?.kind == ResultKind.artist;
    // The playing song is named in your accent colour, like in every list.
    final playing = kept != null && context.select<PlayerService, bool>((p) => p.current?.id == kept.id);

    final String title, type, by;
    if (track != null) {
      (title, type, by) = (track.title, tr('Song'), track.artist);
    } else if (artist) {
      (title, type, by) = (result!.title, tr('Artist'), '');
    } else if (result!.podcast) {
      (title, type, by) = (result.title, tr('Podcast'), result.author.isNotEmpty ? result.author : result.subtitle);
    } else {
      (title, type, by) = (result.title, result.collectionType == 'playlist' ? tr('Playlist') : tr('Album'), result.subtitle);
    }

    void open() {
      // Opened again, it goes back to the top.
      settings.addRecentItem(item);
      // On a phone the keyboard makes way, like Spotify's; the list stays.
      if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      if (track != null) {
        context.read<PlayerService>().playQueue([track], from: track.artist);
      } else if (artist && source != null) {
        openOnce(Navigator.of(context), artistPageKey(result!.title), (_) => ArtistPage(artist: result, source: source));
      } else if (source != null) {
        openCollection(context, result!, source);
      } else if (result!.podcast) {
        openPodcastResult(context, result);
      }
    }

    final art = track != null
        ? Artwork(track: track, url: track.artUrl, size: 52, radius: 4)
        : Artwork(
            url: result!.artUrl,
            size: 52,
            radius: artist ? 0 : 4,
            icon: artist ? Icons.person_rounded : result.podcast ? Icons.podcasts_rounded : Icons.album_rounded,
          );
    // An album, playlist or artist has the menu its card has.
    void menu([Offset? at]) => artist
        ? showArtistCardMenu(context, result!.title, at: at, leading: ClipOval(child: art), result: result, source: source)
        : CardCollection.online(result!, source!).showMenu(context, at: at);
    final hasMenu = result != null && !result.podcast && source != null;
    final row = GestureDetector(
      onSecondaryTapUp: track != null ? (d) => showTrackMenuAt(context, track, d.globalPosition) : hasMenu ? (d) => menu(d.globalPosition) : null,
      child: ListTile(
        leading: artist ? ClipOval(child: art) : art,
        title: Text(title,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: playing ? TextStyle(color: scheme.primary) : null),
        subtitle: Row(children: [
          if (track?.explicit ?? false) const Padding(padding: EdgeInsets.only(right: 6), child: ExplicitBadge()),
          Expanded(
            child: Text([type, if (by.isNotEmpty) by].join(' • '),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
        ]),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (track != null && context.read<UserLibrary?>() != null) LikeButton(track: track),
          IconButton(tooltip: tr('Remove'), icon: const Icon(Icons.close_rounded), onPressed: () => settings.removeRecentItem(item)),
        ]),
        onTap: open,
        onLongPress: track != null ? () => showTrackActions(context, track) : hasMenu ? menu : null,
      ),
    );
    // Swiped into the queue like a song in any other list, on touch screens.
    if (track == null || !track.isPlayable || !SwipeToQueue.available) return row;
    return SwipeToQueue(
      onQueue: () {
        context.read<PlayerService>().addToQueue(track);
        queuedToast(context);
      },
      child: row,
    );
  }
}
