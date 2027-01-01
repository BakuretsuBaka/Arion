import '../../services/arion_server.dart';
import '../episode_details.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/music_video.dart';
import '../../services/podcast_share.dart';
import '../../core/credits.dart';
import '../../core/track.dart';
import 'add_to_playlist_sheet.dart';
import 'pointer_popup.dart';
import '../audio_lab_page.dart' show canRemix, openInAudioLab;
import '../../services/artist_names.dart';
import '../../services/artwork_cache.dart';
import '../../services/downloads.dart';
import '../../services/song_details.dart';
import '../cover_dialog.dart';
import '../../services/library.dart';
import '../../services/reveal_file.dart';
import '../../services/podcast_library.dart';
import '../../sources/podcasts.dart';
import '../podcast_pages.dart';
import '../../services/jam.dart';
import '../jam_sheet.dart';
import 'open_once.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/track_metadata.dart';
import '../edit_track_dialog.dart';
import '../../core/errors.dart';
import '../../services/archive_account.dart';
import '../../services/archive_prepare.dart';
import '../../services/archive_upload.dart';
import '../upload_dialog.dart';
import '../../services/local_upload.dart';
import '../../services/lyrics.dart';
import '../../services/sharing.dart';
import '../../services/song_credits.dart';
import '../../sources/youtube_music.dart';
import '../../services/song_radio.dart';
import '../../services/user_library.dart';
import '../../sources/source.dart';
import '../artist_page.dart';
import '../collection_page.dart';
import 'artist_fix_dialog.dart';
import 'artwork.dart';
import 'credits_dialog.dart';
import 'save_track_file.dart';
import '../../l10n/tr.dart';
import 'sleep_timer.dart';
import '../song_code_dialog.dart';
import 'audio_lab_icon.dart';
import 'shuffle_icon.dart';
import '../../services/share_origin.dart';
import 'tab_shell.dart';

/// For messages from outside any page (the app's own messenger).
final appMessenger = GlobalKey<ScaffoldMessengerState>();

void toastAnywhere(String msg) => appMessenger.currentState
  ?..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
}

/// "Added to queue", with the way there.
void queuedToast(BuildContext context) {
  // The row it was asked from may be gone by the time it is tapped.
  final navigator = Navigator.of(context, rootNavigator: true);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text((context.read<JamService?>()?.active ?? false) ? tr('Added to the Jam’s queue') : tr('Added to queue')),
      behavior: SnackBarBehavior.floating,
      persist: false,
      action: SnackBarAction(
        label: tr('Open'),
        onPressed: () {
          if (navigator.mounted) openQueue(navigator.context);
        },
      ),
    ));
}

/// "Opening link…", which stays until whatever follows takes it away: the
/// thing opened, or what went wrong.
void openingToast(BuildContext context, [String? message]) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message ?? tr('Opening link…')),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(minutes: 3),
      showCloseIcon: true,
    ));
}

String likeMessage(BuildContext context, Track t, {required bool nowLiked}) {
  // A Jam host's file is liked once its copy is here.
  if (t.fromJamHost) {
    return !nowLiked ? tr('Removed from Liked Songs') : context.read<UserLibrary>().isLiked(t) ? tr('Added to Liked Songs') : tr('Downloading “{0}”…', [t.title]);
  }
  final original = t.remix == null ? t : context.read<UserLibrary>().sourceOf(t);
  final offline = original.isDownloadable && context.read<SettingsService>().downloadLiked;
  if (nowLiked) return offline ? tr('Added to Liked Songs — downloading') : tr('Added to Liked Songs');
  return offline ? tr('Removed from Liked Songs — download deleted') : tr('Removed from Liked Songs');
}

/// Saves an episode to Your Episodes, or takes it out.
void toggleEpisode(BuildContext context, Track track) {
  final user = context.read<UserLibrary>();
  user.toggleSavedEpisode(track);
  toast(context, user.isEpisodeSaved(track) ? tr('Saved to Your Episodes') : tr('Removed from Your Episodes'));
}

/// Whether [what], by name or number, is to leave Liked Songs.
Future<bool> askUnlike(BuildContext context, String what) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Remove from Liked Songs?')),
      content: Text(what),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        FilledButton(autofocus: true, onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Remove'))),
      ],
    ),
  );
  return ok == true;
}

/// Asks before songs leave Liked Songs, then takes them out with an Undo.
/// [message] is what the banner says. True when they were taken out.
Future<bool> confirmUnlike(BuildContext context, List<Track> tracks, {String? message}) async {
  final user = context.read<UserLibrary>();
  final messenger = ScaffoldMessenger.of(context);
  final said = message ?? likeMessage(context, tracks.first, nowLiked: false);
  if (!await askUnlike(context, tracks.length == 1 ? '“${tracks.single.title}”' : songCountText(tracks.length))) return false;
  user.unlikeUndoably(tracks);
  // The row it was asked from may be gone by now.
  if (messenger.mounted) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(said),
        behavior: SnackBarBehavior.floating,
        persist: false,
        // At the right of the text, also where the word is long.
        actionOverflowThreshold: 1,
        action: SnackBarAction(label: tr('Undo'), onPressed: user.undoRemoval),
      ));
  }
  return true;
}

class LikeButton extends StatelessWidget {
  const LikeButton({super.key, required this.track, this.size});
  final Track track;
  final double? size;

  @override
  Widget build(BuildContext context) {
    // Episodes aren't saved to Liked Songs; the show is followed instead.
    if (track.isPodcast) return const SizedBox.shrink();
    final user = context.read<UserLibrary>();
    final radio = track.isRadio;
    // For a station, ♡ saves it to Your stations instead of Liked Songs.
    final liked = context.select<UserLibrary, bool>((user) => radio ? user.isStationSaved(track) : user.isLiked(track));
    return IconButton(
      tooltip: radio
          ? (liked ? tr('Remove from Your stations') : tr('Save to Your stations'))
          : (liked ? tr('Remove from Liked Songs') : tr('Save to Liked Songs')),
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
        if (radio) {
          user.toggleStation(track);
          toast(context, liked ? tr('Removed from Your stations') : tr('Saved to Your stations'));
          return;
        }
        if (liked) {
          confirmUnlike(context, [track]);
          return;
        }
        user.like(track);
        toast(context, likeMessage(context, track, nowLiked: true));
      },
    );
  }
}

/// Clears a part of the queue and offers to bring it back.
void clearWithUndo(BuildContext context, PlayerService player, VoidCallback clear) {
  clear();
  if (!player.canUndoClear) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(tr('Queue cleared')),
      behavior: SnackBarBehavior.floating,
      persist: false,
      action: SnackBarAction(label: tr('Undo'), onPressed: player.undoClear),
    ));
}

/// Beside ♡ while a smart shuffle suggestion plays from a playlist of yours:
/// a plus that adds it there, then a minus that takes it out again. Nothing
/// for any other song.
class SuggestionButton extends StatelessWidget {
  const SuggestionButton({super.key, this.at, this.size});

  /// Its place in the queue; the current song without.
  final int? at;
  final double? size;

  /// The playlist a suggestion at [at] can go into.
  static Playlist? listFor(PlayerService player, UserLibrary user, int at) =>
      player.playingContext?.kind != 'playlist' || !player.isSuggested(at) && !player.isKeptSuggestion(at)
          ? null
          : user.playlists.where((p) => p.id == player.playingContext?.playlistId).firstOrNull;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final user = context.watch<UserLibrary?>();
    final at = this.at ?? player.index;
    final list = user == null ? null : listFor(player, user, at);
    if (user == null || list == null) return const SizedBox.shrink();
    final song = player.trackAt(at);
    final added = list.trackIds.contains(song.id);
    return IconButton(
      tooltip: added ? tr('Remove from “{0}”', [list.name]) : tr('Add to this playlist'),
      iconSize: size,
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
        child: Icon(
          added ? Icons.remove_circle_outline_rounded : Icons.add_circle_outline_rounded,
          key: ValueKey(added),
          color: added ? Theme.of(context).colorScheme.primary : null,
        ),
      ),
      onPressed: () {
        if (added) {
          user.removeFromPlaylist(list, song.id);
          player.unkeepSuggestion(song);
          toast(context, tr('Removed from “{0}”', [list.name]));
        } else {
          user.addToPlaylist(list, song);
          player.keepSuggestion(song);
          toast(context, tr('Added to “{0}”', [list.name]));
        }
      },
    );
  }
}

Future<String?> askName(BuildContext context, {String title = 'New playlist', String initial = '', String hint = 'Playlist name'}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr(title)),
      content: TextField(
        controller: c,
        autofocus: true,
        decoration: InputDecoration(hintText: tr(hint)),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(tr('Save'))),
      ],
    ),
  );
}

/// Takes songs out of [pl], with an Undo (also ⌘/Ctrl+Z).
void removeSongs(BuildContext context, Playlist pl, List<String> ids) {
  final user = context.read<UserLibrary>();
  user.removeFromPlaylistUndoably(pl, ids);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(tr('Removed from “{0}”', [pl.name])),
      behavior: SnackBarBehavior.floating,
      persist: false,
      action: SnackBarAction(label: tr('Undo'), onPressed: user.undoRemoval),
    ));
}

/// Adds [tracks] to [pl] and says how that went.
Future<String> addSongsTo(UserLibrary user, Playlist pl, List<Track> tracks) async {
  final added = await user.addSongsToPlaylist(pl, tracks);
  if (added == 0 && tracks.any((t) => t.fromJamHost && user.hostCopy(t.id) == null)) {
    return tr('Couldn’t get that song');
  }
  return added == 0 ? tr('Already in “{0}”', [pl.name]) : tr('Added to “{0}”', [pl.name]);
}

/// The menu for several picked songs.
Future<void> showSelectionMenu(BuildContext context, List<Track> tracks, Offset position, {Playlist? playlist, List<(IconData, String, VoidCallback)> also = const []}) {
  final player = context.read<PlayerService>();
  final user = context.read<UserLibrary>();
  final playable = [for (final t in tracks) if (player.canPlay(t)) user.resolve(t)];
  final music = [for (final t in tracks) if (t.isPlayable && !t.isPodcast && !t.isRadio) t];
  final files = [
    for (final t in tracks)
      // A remix's file is its original's: not for editing through it.
      if (!t.isRadio && !t.isPodcast && t.remix == null)
        if (user.playableFile(t) case final file?) (user.resolve(t), file),
  ];
  void queue({required bool next}) {
    player.addAllToQueue(playable, next: next);
    toast(context, tr('Added {0} to the queue', [songCountText(playable.length)]));
  }

  return _popUp(context, position, [
    [
      if (music.isNotEmpty)
        _TrackAction(Icons.playlist_add_rounded, tr('Add to playlist'), () => showAddToPlaylist(context, music)),
      if (playlist != null)
        _TrackAction(Icons.playlist_remove_rounded, tr('Remove from “{0}”', [playlist.name]), () {
          removeSongs(context, playlist, [for (final t in tracks) t.id]);
        }),
      if (music.isNotEmpty)
        _TrackAction(Icons.favorite_border_rounded, tr('Save to Liked Songs'), () {
          user.likeAll(music);
          toast(context, tr('Added to Liked Songs'));
        }),
      if (playable.isNotEmpty) _TrackAction(Icons.queue_play_next_rounded, tr('Play next'), () => queue(next: true)),
      if (playable.isNotEmpty) _TrackAction(Icons.add_to_queue_rounded, tr('Add to queue'), () => queue(next: false)),
    ],
    [
      if (files.isNotEmpty)
        _TrackAction(Icons.edit_outlined, tr('Edit metadata'), () => editManyMetadata(context, files, without: tracks.length - files.length)),
    ],
    [for (final (icon, label, run) in also) _TrackAction(icon, label, run)],
  ].where((g) => g.isNotEmpty).toList());
}

Future<void> showAddToPlaylist(BuildContext context, List<Track> tracks) async {
  final user = context.read<UserLibrary>();
  final messenger = ScaffoldMessenger.of(context);
  final choice = desktopMenus
      ? await showAtPointer<PlaylistChoice>(context, width: 340, builder: (_) => AddToPlaylistSheet(tracks: tracks, popup: true))
      : await showModalBottomSheet<PlaylistChoice>(
          context: context,
          useRootNavigator: true,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (_) => AddToPlaylistSheet(tracks: tracks),
        );
  if (choice == null) return;
  final (:add, :remove, :created) = choice;
  // Before adding, so "Undo" is for what was taken out here.
  for (final pl in remove) {
    user.removeFromPlaylistUndoably(pl, [for (final t in tracks) user.hostCopy(t.id)?.id ?? t.id]);
  }
  final added = [for (final pl in add) await addSongsTo(user, pl, tracks)];
  final changes = add.length + remove.length;
  final message = changes > 1
      ? tr('Playlists updated')
      : added.isNotEmpty
      ? added.single
      : remove.isNotEmpty
      ? tr('Removed from “{0}”', [remove.single.name])
      : created != null
      ? tr('Created “{0}”', [created])
      : null;
  if (message == null || !messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      persist: false,
      action: remove.length == 1 && add.isEmpty ? SnackBarAction(label: tr('Undo'), onPressed: user.undoRemoval) : null,
    ));
}

/// An episode's "artist" and "album" are its show: open the show's page.
bool openPodcastOf(BuildContext context, Track t) {
  final feed = t.showFeed;
  if (feed == null) return false;
  openPodcastShow(context, PodcastShow(feedUrl: feed, title: t.album, artUrl: t.artUrl));
  return true;
}

/// Opens the album a track belongs to: your library's version merged with the
/// full album from its source when available.
void openAlbumOf(BuildContext context, Track t) {
  if (openPodcastOf(context, t)) return;
  final lib = context.read<LibraryService>();
  var local = lib.albums.where((a) => a.tracks.first.albumKey == t.albumKey).firstOrNull;
  final offline = context.read<SettingsService>().offlineMode;
  final loader = offline ? null : fullAlbumLoader(context.read<List<OnlineSource>>(), t);
  // A Mail.ru song's album is Mail.ru's, not your copy from another source
  // that happens to have the same name.
  if (loader != null && t.origin == TrackOrigin.mailru) local = null;
  openOnce(
    Navigator.of(context),
    loader != null && t.origin == TrackOrigin.mailru ? 'mailru:${albumPageKey(t.albumKey)}' : albumPageKey(t.albumKey),
    (_) => CollectionPage(
        title: t.shownAlbum,
        subtitle: t.origin == TrackOrigin.musify && loader != null ? '' : t.artist,
        artBytes: local?.artBytes ?? t.artBytes,
        artPath: local?.artPath ?? t.artPath,
        artUrl: local?.artUrl ?? t.artUrl,
        tracks: local?.tracks ?? [t],
        useLoadedAlbumTitle: (t.origin == TrackOrigin.musify || t.origin == TrackOrigin.mailru) && loader != null,
        loader: loader,
        isAlbum: true,
    ),
  );
}

String _artistKey(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// The search hit that is [name]. Sources list near-copies, often empty ones
/// (JioSaavn has a "Sos Mula" beside "SosMula"), so the same spelling wins
/// over one that only matches without spaces and punctuation, and an artist
/// with a picture over one without.
OnlineResult? bestArtist(List<OnlineResult> hits, String name) {
  final matches = [for (final a in hits) if (_artistKey(a.title) == _artistKey(name)) a];
  int rank(OnlineResult a) =>
      (a.title.trim().toLowerCase() == name.trim().toLowerCase() ? 2 : 0) + (a.artUrl != null ? 1 : 0);
  OnlineResult? best;
  for (final a in matches) {
    if (best == null || rank(a) > rank(best)) best = a;
  }
  return best;
}

/// Who the "Artist profile" button asks, in turn: the sources your songs by
/// them came from ([yours], most songs first; switched off or not), then the
/// switched-on ones in [all], which is in your Settings order.
List<OnlineSource> profileSources(List<OnlineSource> all, List<String> yours, bool Function(String id) enabled) {
  final byId = {for (final s in all) s.id: s};
  return [
    for (final id in yours) ?byId[id],
    for (final s in all)
      if (!yours.contains(s.id) && enabled(s.id)) s,
  ];
}

/// Artist pages being looked up, and for which tab, so a double click opens one.
final _openingArtists = <(NavigatorState, String)>{};

/// Opens the artist [named], else the first one of [t]: their page on the platform the song is
/// from when it has one, else on another source with that exact artist,
/// otherwise their songs in your library. [online] is the "Artist profile"
/// button on that last page: only their page will do, and no one song says
/// where they are from (see [profileSources]).
/// The page of an artist none of your songs is by.
Future<void> openArtistNamed(BuildContext context, String name) =>
    openArtistOf(context, Track(id: 'artist:$name', title: '', artist: name, origin: TrackOrigin.local), named: name);

Future<void> openArtistOf(BuildContext context, Track t, {String? named, bool online = false}) async {
  if (openPodcastOf(context, t)) return;
  final name = named?.trim() ?? Track.primaryArtist(t.artist);
  final sources = context.read<List<OnlineSource>>();
  final lib = context.read<LibraryService>();
  // Asked for from the large player, it stays with the tab that was on screen.
  final nav = pagesFor(Navigator.of(context));
  // Their online page is a step on from your songs by them, not the same page.
  final page = online ? 'profile:${artistPageKey(name)}' : artistPageKey(name);
  // Already there, or still looking them up from an earlier click.
  if (isOnTop(nav, page)) return showTabs(nav);
  final opening = (nav, page);
  if (!_openingArtists.add(opening)) return;
  // The platform the song comes from first, then the others.
  final settings = context.read<SettingsService>();
  // Switched-off sources are only asked about their own songs.
  bool usable(OnlineSource s) => settings.sourceEnabled(s.id) || s.id == t.origin.name;
  final ordered = settings.offlineMode
      ? <OnlineSource>[]
      : online
      ? profileSources(settings.inSourceOrder(sources, (s) => s.id), lib.sourcesOf(name), settings.sourceEnabled)
      : [
          ...sources.where((s) => s.id == t.origin.name),
          ...sources.where((s) => s.id != t.origin.name && usable(s)),
        ];
  for (final s in ordered) {
    try {
      final hit = (s.id == t.origin.name ? await s.artistOf(t, name) : null) ?? bestArtist(await s.searchArtists(name), name);
      if (hit != null) {
        _openingArtists.remove(opening);
        openOnce(nav, page, (_) => ArtistPage(artist: hit, source: s));
        return;
      }
    } catch (_) {
      // try the next source
    }
    // Its tab was taken away meanwhile.
    if (!nav.mounted) break;
  }
  final local = lib.artists.where((a) => _artistKey(a.name) == _artistKey(name)).firstOrNull;
  _openingArtists.remove(opening);
  if (online) {
    if (nav.mounted) toast(nav.context, tr('No artist page found'));
    return;
  }
  openOnce(
    nav,
    page,
    (_) => CollectionPage(
      title: name,
      subtitle: tr('Artist'),
      tracks: local?.tracks ?? [if (t.title.isNotEmpty) t],
      artBytes: local?.artBytes ?? t.artBytes,
      artPath: local?.artPath ?? t.artPath,
      artUrl: local?.artUrl ?? t.artUrl,
      artistName: name,
      icon: Icons.person_rounded,
    ),
  );
}

class _TrackAction {
  const _TrackAction(this.icon, this.label, this.run, {this.id}) : lab = false;

  /// Audio Lab has an icon of its own.
  const _TrackAction.lab(this.label, this.run, {this.id}) : icon = Icons.science_rounded, lab = true;

  /// Its name in [songMenuEntries]; null for one that can't be left out.
  final String? id;
  /// Null for an entry that isn't ticked.
  final IconData? icon;
  final bool lab;
  final String label;
  final VoidCallback run;
}

/// Whether [t] shows a cover of its own.
bool hasCover(BuildContext context, Track t) {
  final shown = context.read<LibraryService?>()?.resolveForDisplay(t) ?? context.read<UserLibrary>().resolveForDisplay(t);
  // An artist's photo standing in (Mail.ru) is not a cover.
  final details = SongDetails.shared;
  return shown.artPath != null ||
      shown.artBytes != null ||
      (SongDetails.needsCover(t)
          ? details.knownCover(t) != null && !details.showsArtistPhoto(t)
          : shown.artUrl != null) ||
      context.read<ArtworkCache?>()?.archivePathFor(t, verify: false) != null;
}

/// What you can do with a song, in groups (the right-click menu draws a line
/// between groups, like Spotify's).
List<List<_TrackAction>> _trackActions(BuildContext context, Track track, Playlist? playlist, {bool nowPlaying = false}) {
  final player = context.read<PlayerService>();
  final user = context.read<UserLibrary>();
  final hidden = context.read<SettingsService>().songMenuHidden;
  List<_TrackAction> shown(List<_TrackAction> group) => [for (final a in group) if (!hidden.contains(a.id)) a];
  // The phone player has no button of its own for it.
  final sleep = nowPlaying && MediaQuery.sizeOf(context).width <= 760
      ? _TrackAction(player.sleepActive ? Icons.bedtime_rounded : Icons.bedtime_outlined,
          player.sleepActive ? '${tr('Sleep timer')} ✓' : tr('Sleep timer'), () => showSleepTimer(context), id: 'sleep')
      : null;
  // Also below the player, but looked for here too.
  final queue = nowPlaying && MediaQuery.sizeOf(context).width <= 760
      ? _TrackAction(Icons.queue_music_rounded, tr('Go to queue'),
          () => openQueue(context))
      : null;
  if (track.isRadio) {
    final saved = user.isStationSaved(track);
    return [
      [
        _TrackAction(saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            saved ? tr('Remove from Your stations') : tr('Save to Your stations'), () {
          user.toggleStation(track);
          toast(context, saved ? tr('Removed from Your stations') : tr('Saved to Your stations'));
        }, id: 'like'),
        _TrackAction(Icons.queue_play_next_rounded, tr('Play next'), () {
          player.addToQueue(track, next: true);
          toast(context, tr('“{0}” plays next', [track.title]));
        }, id: 'playNext'),
        ?queue,
        ?sleep,
      ],
      [
        if (track.pageUrl != null)
          _TrackAction(Icons.open_in_new_rounded, tr('Open station website'),
              () => launchUrl(Uri.parse(track.pageUrl!), mode: LaunchMode.externalApplication), id: 'openPage'),
      ],
    ].map(shown).where((g) => g.isNotEmpty).toList();
  }
  final liked = user.isLiked(track);
  final downloaded = user.downloadedPath(track) != null;
  // A remix's file is its original's: not for editing or copying through it.
  final file = track.remix == null ? user.playableFile(track) : null;
  final offline = context.read<SettingsService>().offlineMode;
  final settings = context.read<SettingsService>();
  final youtube = settings.sourceEnabled('youtube') ? context.read<List<OnlineSource>?>()?.whereType<YouTubeMusicSource>().firstOrNull : null;
  // So "Go to artist" knows which names belong together.
  ArtistNames.shared?.check(track.artist);
  return [
    [
      if (track.isPlayable)
        _TrackAction(Icons.playlist_add_rounded, tr('Add to playlist'), () => showAddToPlaylist(context, [track]), id: 'addToPlaylist'),
      if (playlist != null)
        _TrackAction(Icons.playlist_remove_rounded, tr('Remove from “{0}”', [playlist.name]),
            () => removeSongs(context, playlist, [track.id])),
      if (track.isPlayable && !track.isPodcast)
        _TrackAction(liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            liked ? tr('Remove from Liked Songs') : tr('Save to Liked Songs'), () {
          if (liked) {
            confirmUnlike(context, [track]);
            return;
          }
          user.like(track);
          toast(context, likeMessage(context, track, nowLiked: true));
        }, id: 'like'),
      if (track.isPodcast)
        _TrackAction(
          user.isEpisodeSaved(track) ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
          user.isEpisodeSaved(track) ? tr('Remove from Your Episodes') : tr('Save to Your Episodes'),
          () => toggleEpisode(context, track), id: 'like'),
      if (player.canPlay(track))
        _TrackAction(Icons.queue_play_next_rounded, tr('Play next'), () {
          player.addToQueue(user.resolve(track), next: true);
          toast(context, tr('“{0}” plays next', [track.title]));
        }, id: 'playNext'),
      if (player.canPlay(track))
        _TrackAction(Icons.add_to_queue_rounded, tr('Add to queue'), () {
          player.addToQueue(user.resolve(track));
          queuedToast(context);
        }, id: 'addToQueue'),
      ?queue,
      // A song that failed to download can be retried from here.
      if (!offline && track.isDownloadable && !downloaded && context.read<DownloadService>().jobFor(track)?.error != null)
        _TrackAction(Icons.download_rounded, '${tr('Retry download')}\n${context.read<DownloadService>().jobFor(track)!.error}', () {
          context.read<DownloadService>().download(track, context.read<SettingsService>().downloadFolder);
          toast(context, tr('Downloading “{0}”…', [track.title]));
        }),
      // A copy of the file wherever the user wants it.
      if (track.remix != null
          ? canSaveRemix(user, user.sourceOf(track), offline: offline)
          : (!offline && track.isDownloadable) || downloaded)
        _TrackAction(Icons.save_alt_rounded, tr('Save file as…'), () => saveTrackFileAs(context, track), id: 'saveFile'),
      // Computers only: phones keep these files where file apps can't point.
      if (file != null && (Platform.isMacOS || Platform.isWindows || Platform.isLinux))
        _TrackAction(Icons.folder_open_rounded, tr('View in files'), () => revealFile(file), id: 'viewFiles'),
    ],
    [
      if (!track.isPodcast && !hasCover(context, track))
        _TrackAction(Icons.add_photo_alternate_outlined, tr('Apply cover image'), () => applyCoverImage(context, track), id: 'cover'),
      // Offered for every file, so a format that can't be written says so.
      if (user.hasRemix(track.id))
        _TrackAction(Icons.edit_outlined, tr('Edit metadata'), () => editTrackMetadata(context, track, ''), id: 'editMetadata')
      else if (file != null)
        _TrackAction(Icons.edit_outlined, tr('Edit metadata'), () {
          if (TrackMetadata.editable(file)) {
            editTrackMetadata(context, track, file);
          } else {
            editTrackMetadata(context, track, file, appOnly: true);
          }
        }, id: 'editMetadata'),
      if (track.remix != null)
        _TrackAction.lab(tr('Edit in Audio Lab'), () => openInAudioLab(context, track), id: 'audioLab')
      else if (canRemix(track))
        _TrackAction.lab(tr('Remix in Audio Lab'), () => openInAudioLab(context, track), id: 'audioLab'),
      if (user.hasRemix(track.id))
        _TrackAction(Icons.delete_outline_rounded, tr('Delete remix'), () => confirmDeleteRemix(context, track)),
      // A remix has its own speed.
      if (nowPlaying && track.remix == null && !track.isRadio)
        _TrackAction(Icons.speed_rounded, tr('Playback speed ({0})', [_speedLabel(player.speed)]), () => showPlaybackSpeed(context), id: 'speed'),
      ?sleep,
      if (!offline && track.isPlayable && !track.isPodcast)
        _TrackAction(Icons.auto_awesome_motion_rounded, tr('Start song mix'), () => startSongRadio(context, track), id: 'songRadio'),
      if (track.showFeed case final feed?)
        _TrackAction(Icons.podcasts_rounded, tr('Go to show'), () => openPodcastShow(context, PodcastShow(feedUrl: feed, title: track.album, artUrl: track.artUrl)), id: 'goToShow'),
      if (!offline && track.showFeed != null && track.origin == TrackOrigin.podcast && (context.read<SettingsService?>()?.podcastExtras ?? false))
        _TrackAction(Icons.segment_rounded, tr('Chapters and details'), () => showEpisodeDetails(context, track), id: 'chapters'),
      if (track.isPodcast)
        _TrackAction(
          context.read<PodcastLibrary>().isPlayed(track) ? Icons.radio_button_unchecked_rounded : Icons.check_circle_outline_rounded,
          context.read<PodcastLibrary>().isPlayed(track) ? tr('Mark as unplayed') : tr('Mark as played'),
          () => context.read<PodcastLibrary>().setPlayed(track, !context.read<PodcastLibrary>().isPlayed(track)), id: 'markPlayed'),
      if (track.artist != 'Unknown artist' && !track.isPodcast)
        _TrackAction(Icons.person_rounded, tr('Go to artist'), () => openArtistOf(context, track), id: 'goToArtist'),
      if (track.artist != 'Unknown artist' && !track.isPodcast && !track.isRadio && creditJoins(track.artist).isNotEmpty)
        _TrackAction(Icons.people_alt_rounded, tr('Fix artist names'), () => showArtistFixDialog(context, track.artist), id: 'fixArtistNames'),
      if (track.album != 'Unknown album' && !track.isPodcast)
        _TrackAction(Icons.album_rounded, tr('Go to album'), () => openAlbumOf(context, track), id: 'goToAlbum'),
      if (!offline && canFindVideo(track, youtube: youtube != null))
        _TrackAction(Icons.ondemand_video_rounded, tr('Watch music video'), () => watchMusicVideo(context, track, youtube), id: 'musicVideo'),
      if (!offline && CreditsLookup.canAsk(track, youtube: youtube != null))
        _TrackAction(Icons.badge_outlined, tr('Song credits'), () => showSongCredits(context, track, CreditsLookup(youtube: youtube)), id: 'credits'),
    ],
    [
      if (hasSongCode(track) || track.isPodcast && !track.isRadio)
        _TrackAction(Icons.qr_code_rounded, tr('Arion code'), () => showSongCode(context, track), id: 'arionCode'),
      // A feed's episode has no page of its own stored: its link is looked up.
      if (track.origin == TrackOrigin.podcast)
        _TrackAction(isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy link'),
            () => sharePodcast(context, episode: track), id: 'share')
      else if (songLink(track, context.read<UserLibrary>()) != null ||
          copiesSongCode(track, context.read<SettingsService>()) &&
              (!canUpload(context, track) || context.read<UserLibrary>().downloadedPaths.contains(track.path)))
        _TrackAction(isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy song link'),
            () => shareSong(context, track), id: 'share')
      // Only a file with no link otherwise, and only when turned on.
      // A download's file isn't one of yours: it came from online.
      else if (canUpload(context, track) && !context.read<UserLibrary>().downloadedPaths.contains(track.path))
        _TrackAction(isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy song link'),
            () => shareUpload(context, track), id: 'share'),
      if (track.pageUrl != null && !track.isPlayable)
        _TrackAction(Icons.open_in_new_rounded, tr('Open on {0}', [track.origin.label]),
            () => launchUrl(Uri.parse(track.pageUrl!), mode: LaunchMode.externalApplication), id: 'openPage'),
    ],
  ].map(shown).where((g) => g.isNotEmpty).toList();
}

/// Looks for [track]'s music video and opens it in the browser or YouTube.
Future<void> watchMusicVideo(BuildContext context, Track track, YouTubeMusicSource? youtube) async {
  toast(context, tr('Looking for the music video…'));
  try {
    final video = await findMusicVideo(track, youtube: youtube).timeout(const Duration(seconds: 25));
    if (video == null) {
      toastAnywhere(tr('No music video found'));
    } else {
      await launchUrl(Uri.parse(video), mode: LaunchMode.externalApplication);
    }
  } catch (e) {
    logError('Could not look for a music video', e);
    toastAnywhere(tr('Couldn’t open link: {0}', [friendlyError(e)]));
  }
}

Future<void> confirmDeleteRemix(BuildContext context, Track track) async {
  final user = context.read<UserLibrary>();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Delete remix')),
      content: Text(tr('“{0}” is removed from your library and playlists. The original song stays.', [track.title])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'))),
      ],
    ),
  );
  if (ok == true) user.deleteRemix(track.id);
}

/// Plays the song, then similar songs, once those are found; just the song if
/// there are none.
Future<void> startSongRadio(BuildContext context, Track track, {String? label, Future<List<Track>> Function()? station}) async {
  final player = context.read<PlayerService>();
  final settings = context.read<SettingsService>();
  final sources = context.read<List<OnlineSource>>()
      .where((s) => settings.sourceEnabled(s.id))
      .toList();
  final user = context.read<UserLibrary>();
  toast(context, tr('Starting mix…'));
  final asked = player.playRequests;
  final songs = await buildSongRadio(track, sources, artist: label, station: station);
  // You picked something else to play meanwhile: that stays.
  if (player.playRequests != asked) return;
  if (songs.length < 2 && context.mounted) toast(context, tr('No similar songs found, playing just this one'));
  await player.playQueue(songs.map(user.resolve).toList(), start: 0, shuffled: false, from: tr('Mix • {0}', [label ?? track.title]));
}

String _speedLabel(double v) => v == 1 ? tr('Normal') : '${v}x';

Future<void> showPlaybackSpeed(BuildContext context) {
  final player = context.read<PlayerService>();
  final settings = context.read<SettingsService>();
  var keepPitch = settings.preservePitch;
  // Podcasts and songs have one each, kept for the next time.
  final podcast = player.current?.isPodcast ?? false;
  void choose(double v) {
    podcast ? settings.podcastSpeed = v : settings.musicSpeed = v;
    player.useSpeeds(settings.musicSpeed, settings.podcastSpeed);
  }

  if (desktopMenus) {
    return _popUp(context, pointerSpot(context), [
      [
        for (final v in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
          _TrackAction(player.speed == v ? Icons.check_rounded : null, _speedLabel(v), () => choose(v)),
      ],
      [
        _TrackAction(keepPitch ? Icons.check_rounded : null, tr('Preserve pitch'), () {
          settings.preservePitch = !keepPitch;
          player.setPreservePitch(!keepPitch).ignore();
        }),
      ],
    ]);
  }
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(tr('Playback speed'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(tr(podcast ? 'For all podcasts' : 'For all songs'), style: TextStyle(color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
          ),
          for (final v in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
            ListTile(
              title: Text(_speedLabel(v)),
              trailing: player.speed == v ? const Icon(Icons.check_rounded) : null,
              onTap: () {
                choose(v);
                Navigator.pop(ctx);
              },
            ),
          const Divider(height: 1),
          StatefulBuilder(
            builder: (context, redraw) => SwitchListTile(
              title: Text(tr('Preserve pitch')),
              value: keepPitch,
              onChanged: (v) {
                redraw(() => keepPitch = v);
                settings.preservePitch = v;
                player.setPreservePitch(v).ignore();
              },
            ),
          ),
        ]),
      ),
    ),
  );
}

/// The song menu from the ⋯ button or a long press: a sheet, or on a computer
/// the small menu by the mouse.
Future<void> showTrackActions(BuildContext context, Track track, {Playlist? playlist, bool nowPlaying = false}) async {
  if (desktopMenus) return showTrackMenuAt(context, track, pointerSpot(context), playlist: playlist, nowPlaying: nowPlaying);
  final groups = _trackActions(context, track, playlist, nowPlaying: nowPlaying);
  final picked = await showModalBottomSheet<VoidCallback>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: Artwork(
                track: track,
                bytes: track.artBytes,
                url: track.artUrl,
                size: 48,
                radius: 10,
                icon: track.isRadio ? Icons.radio_rounded : Icons.music_note_rounded,
                name: track.isRadio ? track.title : null),
            title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('${track.artist} • ${track.origin.label}', maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const Divider(),
          for (final a in groups.expand((g) => g))
            ListTile(leading: a.lab ? const AudioLabIcon() : Icon(a.icon), title: Text(a.label), onTap: () => Navigator.pop(ctx, a.run)),
        ]),
      ),
    ),
  );
  if (context.mounted) picked?.call();
}

/// The song menu as a small pop-up at the pointer (right-click), like
/// Spotify's desktop context menu.
Future<void> showTrackMenuAt(BuildContext context, Track track, Offset position, {Playlist? playlist, bool nowPlaying = false}) =>
    _popUp(context, position, _trackActions(context, track, playlist, nowPlaying: nowPlaying));

/// The same small pop-up for other things' menus (playlists, folders).
Future<void> showPointerMenu(BuildContext context, Offset position, List<(IconData, String, VoidCallback)> actions) =>
    _popUp(context, position, [[for (final (icon, label, run) in actions) _TrackAction(icon, label, run)]]);

/// What a page or playlist can do: a sheet from the bottom on a phone, headed
/// by what it is about, and a menu at the mouse on a computer.
Future<void> showActionsMenu(
  BuildContext context,
  List<(IconData, String, VoidCallback)> actions, {
  required Widget leading,
  required String title,
  required String subtitle,
  Offset? at,
}) {
  if (at != null || desktopMenus) return showPointerMenu(context, at ?? pointerSpot(context), actions);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        ListTile(
          leading: leading,
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        const Divider(height: 8),
        for (final (icon, label, run) in actions)
          ListTile(
            leading: Icon(icon),
            title: Text(label),
            onTap: () {
              Navigator.pop(sheet);
              run();
            },
          ),
      ]),
    ),
  );
}

Future<void> _popUp(BuildContext context, Offset position, List<List<_TrackAction>> groups) async {
  if (groups.every((g) => g.isEmpty)) return;
  final scheme = Theme.of(context).colorScheme;
  final overlay = Overlay.of(context, rootOverlay: true).context.findRenderObject() as RenderBox;
  final picked = await showMenu<VoidCallback>(
    context: context,
    useRootNavigator: true,
    position: RelativeRect.fromRect(position & Size.zero, Offset.zero & overlay.size),
    color: scheme.surfaceContainerHigh,
    elevation: 8,
    menuPadding: const EdgeInsets.all(4),
    constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    popUpAnimationStyle: AnimationStyle.noAnimation,
    items: [
      for (final (i, g) in groups.indexed) ...[
        if (i > 0) const PopupMenuDivider(height: 9),
        for (final a in g)
          PopupMenuItem<VoidCallback>(
            value: a.run,
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              a.lab ? AudioLabIcon(size: 18, color: scheme.onSurfaceVariant) : Icon(a.icon, size: 18, color: scheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Flexible(child: Text(a.label, maxLines: a.label.contains('\n') ? 2 : 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14))),
            ]),
          ),
      ],
    ],
  );
  if (context.mounted) picked?.call();
}

/// Shuffle + the big round play button Spotify puts on albums and playlists.
/// Shuffle is your shuffle setting unless the page passes its own (albums
/// start unshuffled).

class PlayRow extends StatelessWidget {
  const PlayRow({super.key, required this.onPlay, this.playing, this.shuffleOn, this.onToggleShuffle, this.playFirst = false, this.smart = false});

  /// A playlist or Liked Songs, where shuffle can also be smart.
  final bool smart;

  /// Play before shuffle, for the left end of a wide window's action row.
  final bool playFirst;
  final VoidCallback? onPlay;

  /// What [onPlay] plays: while that is on, the button pauses it and goes on
  /// with it instead of starting over.
  final Object? playing;
  final bool? shuffleOn;
  final VoidCallback? onToggleShuffle;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final on = shuffleOn ?? context.select<PlayerService, bool>((player) => player.shuffleSetting);
    // (Watched, not read: going offline takes the third state away.)
    final (mixed, offered) = smart
        ? context.select<PlayerService, (bool, bool)>((player) => (player.smartShuffleSetting, player.smartShuffleAvailable))
        : (false, false);
    final shuffle = IconButton(
        tooltip: mixed || on && !offered ? tr('Disable shuffle') : on ? tr('Enable smart shuffle') : tr('Enable shuffle'),
        iconSize: 28,
        onPressed: onToggleShuffle ?? () => player.toggleShuffleSetting(smart: smart),
        icon: Column(mainAxisSize: MainAxisSize.min, children: [
          ShuffleIcon(smart: mixed, color: on ? scheme.primary : scheme.onSurfaceVariant),
          // Spotify's little dot under an active shuffle.
          Container(
            width: 4,
            height: 4,
            decoration: BoxDecoration(shape: BoxShape.circle, color: on ? scheme.primary : Colors.transparent),
          ),
        ]),
      );
    final (here, heard) = context.select<PlayerService, (bool, bool)>((p) => p.isOn(playing) ? (true, p.playingOrStarting) : (false, false));
    final pauses = here && heard;
    final play = SizedBox(
        width: 56,
        height: 56,
        child: Tooltip(
          message: pauses ? tr('Pause') : tr('Play'),
          child: FilledButton(
            style: FilledButton.styleFrom(
              shape: const CircleBorder(),
              padding: EdgeInsets.zero,
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
            ),
            onPressed: here ? player.toggle : onPlay,
            child: Icon(pauses ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 34),
          ),
        ),
      );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: playFirst ? [play, const SizedBox(width: 8), shuffle] : [shuffle, const SizedBox(width: 8), play],
    );
  }
}

/// Spotify's round download button: outlined arrow when off, progress
/// while downloading, a filled check when everything is on the device.
class DownloadButton extends StatelessWidget {
  const DownloadButton({super.key, required this.on, required this.done, required this.total, required this.onPressed,
      this.offTooltip});
  final bool on;
  final int done;
  final int total;
  final VoidCallback? onPressed;
  final String? offTooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = on && done < total;
    return IconButton(
      tooltip: on ? (busy ? '${tr('Downloaded')} $done/$total' : tr('Downloaded')) : offTooltip ?? tr('Download'),
      icon: Icon(
          on ? (busy ? Icons.downloading_rounded : Icons.download_done_rounded) : Icons.download_for_offline_outlined,
          color: on ? scheme.primary : null),
      onPressed: onPressed,
    );
  }
}

/// Phones share through the system share sheet; desktops copy the link.
bool get isPhone => Platform.isAndroid || Platform.isIOS;

/// What Share does for [t], the same as in its menu. Null when there is
/// nothing to hand out.
VoidCallback? shareAction(BuildContext context, Track t) {
  final user = context.read<UserLibrary>();
  if (t.isRadio) return null;
  if (t.origin == TrackOrigin.podcast) return () => sharePodcast(context, episode: t);
  if (songLink(t, user) != null) return () => shareSong(context, t);
  final settings = context.read<SettingsService>();
  if (canUpload(context, t) && !user.downloadedPaths.contains(t.path)) {
    return () => shareUpload(context, t);
  }
  return copiesSongCode(t, settings) ? () => shareSong(context, t) : null;
}

bool _ownFile(Track t) => t.isLocal && (t.path?.isNotEmpty ?? false) && !t.path!.startsWith('content:');

/// Whether your own files can go to archive.org: switched on and signed in.
bool archiveUploadsOn(BuildContext context) =>
    context.read<SettingsService>().archiveUploads && context.read<ArchiveAccount?>()?.uploadAuth != null;

bool canUpload(BuildContext context, Track t) =>
    (context.read<SettingsService>().localLinks || archiveUploadsOn(context)) && _ownFile(t);

/// Songs being looked for or uploaded, with what is being done, so one isn't
/// sent twice at once.
final _uploading = <String, String>{};

/// The address a failed upload was going to (by [archiveUploadKey]), so trying
/// it again completes that item instead of starting another.
final _unfinished = <String, String>{};

void _uploadingToast(String text, Duration duration) => appMessenger.currentState
  ?..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating, duration: duration, showCloseIcon: true));

/// Gives a link to your own file: the one from an earlier upload while it
/// works, else uploads it, after asking.
/// [again]: its details changed since it was uploaded, so ask to upload it
/// once more, for a new link.
Future<void> shareUpload(BuildContext context, Track t, {bool again = false}) async {
  final user = context.read<UserLibrary>();
  final settings = context.read<SettingsService>();
  final catbox = settings.localLinks;
  final auth = archiveUploadsOn(context) ? context.read<ArchiveAccount?>()?.uploadAuth : null;
  if (!catbox && auth == null) return;
  final hours = settings.linkHours;
  if (_uploading[t.id] case final doing?) {
    toastAnywhere(doing);
    return;
  }
  // The row this was chosen from can be gone by the time there is a question.
  final navigator = Navigator.of(context, rootNavigator: true);
  // Read before the first wait, while the page is surely there.
  final sources = settings.inSourceOrder(
      context.read<List<OnlineSource>>().where((s) => settings.sourceEnabled(s.id) && settings.inAllSearch(s.id)), (s) => s.id);
  final shown = user.resolveForDisplay(t);
  final lyrics = context.read<LyricsService?>();
  final file = File(t.path!);
  final int size;
  try {
    size = await file.length();
  } on FileSystemException {
    toastAnywhere(tr('This file can’t be read'));
    return;
  }
  final any = user.uploadLink(t.id, size: size);
  final onArchive = ArchiveUpload.isLink(any);
  // With catbox off its setting for how long says nothing: one for good will do.
  final known = onArchive ? any : user.uploadLink(t.id, size: size, lifetime: catbox ? hours : -1);
  if (known != null && !again) {
    await _handOut(known, t, settings);
    return;
  }
  if (settings.offlineMode) {
    toastAnywhere(tr('Uploading needs the internet; offline mode is on'));
    return;
  }
  // A song that can be found online has a link there: nothing to upload.
  if (settings.localLinkSearch && !again) {
    if (_uploading.containsKey(t.id)) return;
    _uploading[t.id] = tr('Looking for this song online…');
    _uploadingToast(tr('Looking for this song online…'), const Duration(seconds: 30));
    final online = await LocalUpload.findOnline(t, sources).whenComplete(() => _uploading.remove(t.id));
    appMessenger.currentState?.hideCurrentSnackBar();
    if (online != null) {
      final link = songLink(online)!;
      user.noteOwnLink(t.id, link);
      user.noteOwnCopy(t.id, online);
      await _handOut(link, t, settings);
      return;
    }
  }
  final fits = catbox && size <= LocalUpload.limit(hours);
  if (!fits && auth == null) {
    toastAnywhere(tr('This file is too large to upload ({0} MB at most)', [LocalUpload.limit(hours) ~/ 1000000]));
    return;
  }
  if (!navigator.mounted) return;
  final choice = await showDialog<UploadChoice>(
    context: navigator.context,
    builder: (context) => UploadDialog(
      title: again ? tr('Upload again with the new details?') : tr('Upload this song to get a link?'),
      notes: [
        if (again) tr('The link you have still gives the file as it was. Uploading again makes a new link; the old one keeps working until it expires.'),
      ],
      catboxName: LocalUpload.host(hours),
      catboxText: !fits
          ? null
          : [
              tr('“{0}” is uploaded to {1}. Anyone with the link can get the file, including its tags, and the site sees your IP address. You can’t delete it yourself. Only upload music you are allowed to share.', [t.title, LocalUpload.host(hours)]),
              hours < 0 ? tr('The file stays until nobody has opened it for 2 years.') : tr('The file is removed after {0} hours.', [hours]),
            ].join('\n\n'),
      draft: auth == null ? null : archiveDraft([shown]),
      offerLyrics: lyrics?.enabled ?? false,
      archive: onArchive,
    ),
  );
  if (choice == null || _uploading.containsKey(t.id)) return;
  _uploading[t.id] = tr('Uploading…');
  _uploadingToast(tr('Uploading…'), const Duration(minutes: 30));
  try {
    final String link;
    if (choice.details case final details?) {
      link = (await _toArchive([shown], details, auth!, lyricsFor: choice.lyrics ? lyrics?.get : null)).single;
      user.noteUpload(t.id, link, expires: null, size: size);
    } else {
      // Counted from before the upload, so a link is never thought to last longer.
      final expires = hours < 0 ? null : DateTime.now().add(Duration(hours: hours));
      link = await LocalUpload.upload(file, hours);
      user.noteUpload(t.id, link, expires: expires, size: size, hours: hours);
    }
    appMessenger.currentState?.hideCurrentSnackBar();
    await _handOut(link, t, settings);
  } catch (e) {
    logError('Could not upload a song', e);
    toastAnywhere(e is ArchiveBusyException ? tr(e.toString()) : tr('Upload failed: {0}', [friendlyError(e)]));
  } finally {
    _uploading.remove(t.id);
  }
}

/// [uploadToArchive] under a free address.
Future<List<String>> _toArchive(List<Track> songs, ArchiveDetails details, String auth, {String? album, Future<Lyrics?> Function(Track)? lyricsFor, void Function(int done)? onProgress}) async {
  final key = archiveUploadKey(songs, auth: auth, album: album, lyrics: lyricsFor != null);
  var identifier = _unfinished[key];
  // The same address asked for again, not one typed since.
  if (identifier == null || !RegExp('^${RegExp.escape(details.identifier)}(-\\d+)?\$').hasMatch(identifier)) {
    identifier = await ArchiveUpload.claimIdentifier(details.identifier, client: httpClient);
  }
  _unfinished[key] = identifier;
  final links = await uploadToArchive(songs,
      details: ArchiveDetails(
        title: details.title,
        identifier: identifier,
        description: details.description,
        tags: details.tags,
        creator: details.creator,
        date: details.date,
      ),
      auth: auth,
      album: album,
      lyricsFor: lyricsFor,
      onProgress: onProgress);
  _unfinished.remove(key);
  return links;
}

/// Uploads an album of your own files as one archive.org item, after asking,
/// and hands out its page. One that is there already just hands it out.
/// [code] makes an Arion code of the page's link, which is handed out instead when
/// the setting for that is on.
Future<void> shareAlbumUpload(BuildContext context, List<Track> songs, String album, {String? Function(String link)? code}) async {
  final user = context.read<UserLibrary>();
  final settings = context.read<SettingsService>();
  final auth = context.read<ArchiveAccount?>()?.uploadAuth;
  if (auth == null || songs.isEmpty || !songs.every(_ownFile)) return;
  final key = 'album:${songs.map((t) => t.id).join('\n')}';
  if (_uploading[key] case final doing?) {
    toastAnywhere(doing);
    return;
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final shown = [for (final t in songs) user.resolveForDisplay(t)];
  final lyrics = context.read<LyricsService?>();
  final sizes = <int>[];
  try {
    for (final t in songs) {
      sizes.add(await File(t.path!).length());
    }
  } on FileSystemException {
    toastAnywhere(tr('This file can’t be read'));
    return;
  }
  Future<void> handOut(String item) {
    final link = ArchiveUpload.itemPage(item);
    final asCode = settings.shareArionLinks ? code?.call(link) : null;
    return _handOutLink(asCode ?? link, asCode == null ? tr('Album link copied') : tr('Link copied'));
  }

  final items = {for (final (i, t) in songs.indexed) ArchiveUpload.itemOf(user.uploadLink(t.id, size: sizes[i]))};
  if (items.length == 1 && items.single != null) {
    await handOut(items.single!);
    return;
  }
  if (settings.offlineMode) {
    toastAnywhere(tr('Uploading needs the internet; offline mode is on'));
    return;
  }
  if (!navigator.mounted) return;
  final choice = await showDialog<UploadChoice>(
    context: navigator.context,
    builder: (context) => UploadDialog(title: tr('Upload this album to archive.org?'), draft: archiveDraft(shown, album: album), offerLyrics: lyrics?.enabled ?? false),
  );
  final details = choice?.details;
  if (details == null || _uploading.containsKey(key)) return;
  void progress(int done) {
    final text = tr('Uploading song {0} of {1}…', [done, songs.length]);
    _uploading[key] = text;
    _uploadingToast(text, const Duration(minutes: 30));
  }

  progress(1);
  try {
    final links = await _toArchive(shown, details, auth, album: album, lyricsFor: choice!.lyrics ? lyrics?.get : null, onProgress: (done) {
      if (done < songs.length) progress(done + 1);
    });
    for (final (i, t) in songs.indexed) {
      user.noteUpload(t.id, links[i], expires: null, size: sizes[i]);
    }
    appMessenger.currentState?.hideCurrentSnackBar();
    await handOut(ArchiveUpload.itemOf(links.first)!);
  } catch (e) {
    logError('Could not upload an album', e);
    toastAnywhere(e is ArchiveBusyException ? tr(e.toString()) : tr('Upload failed: {0}', [friendlyError(e)]));
  } finally {
    _uploading.remove(key);
  }
}

Future<void> _handOutLink(String link, String copied) async {
  link = await ArionServer.shorten(link);
  if (Platform.isAndroid || Platform.isIOS) {
    await SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, text: link));
    return;
  }
  await Clipboard.setData(ClipboardData(text: link));
  toastAnywhere(copied);
}

Future<void> _handOut(String link, Track t, SettingsService settings) async {
  link = ArchiveUpload.pageFor(link);
  if (copiesSongCode(t, settings)) link = await ArionServer.shorten(songCode(t, link));
  if (Platform.isAndroid || Platform.isIOS) {
    await SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, text: link));
    return;
  }
  await Clipboard.setData(ClipboardData(text: link));
  toastAnywhere(tr('Song link copied'));
}
