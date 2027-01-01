
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../core/fold.dart';
import '../services/links.dart' show songsAt;
import '../sources/source.dart';
import '../services/library.dart';
import '../services/player.dart';
import '../services/downloads.dart';
import '../services/settings.dart';
import '../services/sharing.dart';
import '../services/user_library.dart';
import '../services/square_cover.dart';
import 'crop_dialog.dart';
import 'widgets/artwork.dart';
import 'widgets/track_actions.dart';
import '../services/page_share.dart';
import '../services/song_code.dart';
import '../core/errors.dart';
import 'song_code_dialog.dart';
import '../l10n/tr.dart';
import 'widgets/pointer_popup.dart';
import 'widgets/tab_shell.dart';

/// A playlist's picture, like Spotify: the user's own photo, else a 2×2 grid
/// of the first four album covers, else the first cover, else an icon.
class PlaylistCover extends StatelessWidget {
  const PlaylistCover({super.key, required this.playlist, this.size, this.radius = 4});
  final Playlist playlist;
  final double? size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final cover = context.select((UserLibrary _) => playlist.cover);
    if (cover != null) {
      return Artwork(file: cover, size: size, radius: radius, icon: Icons.queue_music_rounded);
    }
    context.select((LibraryService library) => library.contentRevision);
    final lib = context.read<LibraryService>();
    return TracksCover(
      tracks: () sync* {
        for (final id in playlist.trackIds) {
          final t = lib.byId(id);
          if (t != null) yield t;
        }
      }(),
      size: size,
      radius: radius,
    );
  }
}

/// A picture made from songs, like Spotify: a 2×2 grid of the first four
/// different album covers, else the first cover, else an icon.
class TracksCover extends StatelessWidget {
  const TracksCover({super.key, required this.tracks, this.size, this.radius = 4, this.icon = Icons.queue_music_rounded});
  final Iterable<Track> tracks;
  final double? size;
  final double radius;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    // One picture per album, so a list of one album isn't four copies.
    final arts = <Track>[];
    final albums = <String>{};
    for (final t in tracks) {
      if (t.artBytes == null && t.artUrl == null && t.artPath == null) continue;
      if (!albums.add(t.albumKey)) continue;
      arts.add(t);
      if (arts.length == 4) break;
    }
    if (arts.length < 4) {
      final t = arts.firstOrNull;
      return Artwork(track: t, bytes: t?.artBytes, url: t?.artUrl, size: size, radius: radius, icon: icon);
    }
    Widget cell(Track t) => Artwork(track: t, bytes: t.artBytes, url: t.artUrl, radius: 0);
    return ClipRRect(
      borderRadius: coverCorners(context, radius),
      child: SizedBox(
        width: size,
        height: size,
        child: AspectRatio(
          aspectRatio: 1,
          child: Column(children: [
            Expanded(child: Row(children: [Expanded(child: cell(arts[0])), Expanded(child: cell(arts[1]))])),
            Expanded(child: Row(children: [Expanded(child: cell(arts[2])), Expanded(child: cell(arts[3]))])),
          ]),
        ),
      ),
    );
  }
}

/// Spotify's "⋯" menu for a playlist. [onDeleted] runs after the playlist is
/// deleted (e.g. to close its page).
/// A right-click passes where it was, [at], for a small menu there instead of
/// the sheet.
Future<void> showPlaylistMenu(BuildContext context, Playlist pl, {VoidCallback? onDeleted, Offset? at}) {
  final user = context.read<UserLibrary>();
  final lib = context.read<LibraryService>();
  final player = context.read<PlayerService>();
  final offline = user.isOffline(pl);
  final tracks = [for (final id in pl.trackIds) ?lib.byId(id)];
  // Only with uploading on: the code holds the uploaded file's link.
  final code = tracks.isNotEmpty && context.read<SettingsService>().playlistUploads;
  final actions = <(IconData, String, VoidCallback)>[
    (Icons.edit_outlined, tr('Edit details'), () => editPlaylistDetails(context, pl)),
    (pl.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded, tr(pl.pinned ? 'Unpin playlist' : 'Pin playlist'), () => user.setPlaylistPinned(pl, !pl.pinned)),
    (Icons.drive_file_move_outlined, tr('Move to folder'), () => movePlaylistToFolder(context, pl)),
    if (pl.savedFrom != null && !context.read<SettingsService>().offlineMode)
      (Icons.sync_rounded, tr('Check for new songs'), () => checkForNewSongs(context, pl)),
    if (tracks.isNotEmpty)
      (Icons.queue_music_rounded, tr('Add to queue'), () {
        player.addAllToQueue(tracks);
        toast(context, tr('Added {0} to the queue', [songCountText(tracks.length)]));
      }),
    if (tracks.isNotEmpty)
      (isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy playlist link'), () => sharePlaylist(context, pl, tracks)),
    if (code)
      (Icons.qr_code_rounded, tr('Arion code'), () async {
        try {
          final link = await playlistUploadLink(context, pl, tracks);
          if (link == null || !context.mounted) return;
          await showPageCode(context, title: pl.name, subtitle: tr('Playlist'),
              code: pageCode(CodeKind.playlist, title: pl.name, subtitle: tr('Playlist'), link: link));
        } catch (e) {
          logError('Could not upload a playlist', e);
          if (context.mounted) toast(context, tr('Upload failed: {0}', [friendlyError(e)]));
        }
      }),
    if (tracks.isNotEmpty)
      (Icons.attach_file_rounded, isPhone ? tr('Share as file') : tr('Save as file…'), () => sharePlaylistFile(context, pl, tracks)),
    (offline ? Icons.download_done_rounded : Icons.download_for_offline_outlined, offline ? tr('Remove download') : tr('Download'), () => setPlaylistOffline(context, pl, !offline)),
    (Icons.delete_outline_rounded, tr('Delete playlist'), () async {
      if (await confirmDeletePlaylist(context, pl)) onDeleted?.call();
    }),
  ];
  return showActionsMenu(
    context,
    actions,
    at: at,
    leading: PlaylistCover(playlist: pl, size: 48),
    title: pl.name,
    subtitle: tr('Playlist • {0}', [songCountText(pl.trackIds.length)]),
  );
}

/// Looks at the online playlist [pl] was saved from, and offers the songs it
/// has now that [pl] hasn't. Nothing is taken out.
Future<void> checkForNewSongs(BuildContext context, Playlist pl) async {
  final user = context.read<UserLibrary>();
  final sources = context.read<List<OnlineSource>>();
  toast(context, tr('Looking for new songs…'));
  final List<Track> online;
  try {
    online = await songsAt(sources, pl.savedFrom!);
  } catch (e) {
    if (context.mounted) toast(context, tr('Could not load: {0}', [friendlyError(e)]));
    return;
  }
  if (!context.mounted) return;
  if (online.isEmpty) return toast(context, tr('That playlist couldn’t be found any more'));
  final fresh = newSongs([for (final id in pl.trackIds) ?user.stored(id)], online, {...pl.trackIds});
  if (fresh.isEmpty) return toast(context, tr('No new songs'));
  final chosen = {for (final t in fresh) t.id};
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, redraw) => AlertDialog(
        title: Text(tr('New songs')),
        contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
        content: SizedBox(
          width: 420,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: fresh.length,
            itemBuilder: (_, i) => CheckboxListTile(
              value: chosen.contains(fresh[i].id),
              title: Text(fresh[i].title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(fresh[i].artist, maxLines: 1, overflow: TextOverflow.ellipsis),
              onChanged: (v) => redraw(() => v ?? false ? chosen.add(fresh[i].id) : chosen.remove(fresh[i].id)),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: chosen.isEmpty ? null : () => Navigator.pop(ctx, true), child: Text(tr('Add'))),
        ],
      ),
    ),
  );
  if (ok != true || !user.playlists.contains(pl)) return;
  final added = await user.addSongsToPlaylist(pl, fresh.where((t) => chosen.contains(t.id)));
  if (context.mounted) toast(context, tr('Added {0} to “{1}”', [songCountText(added), pl.name]));
}

/// The songs of [online] that [mine] hasn't: not one that is there as another
/// source's copy either. One of the same name but another length is another
/// recording.
List<Track> newSongs(List<Track> mine, List<Track> online, Set<String> ids) {
  String name(Track t) => '${foldText(t.title)}|${foldText(t.artist)}';
  final known = <String, List<Duration?>>{};
  for (final t in mine) {
    (known[name(t)] ??= []).add(t.duration);
  }
  bool there(Track t) => (known[name(t)] ?? const []).any((length) {
        final own = t.duration;
        return length == null || own == null || (length - own).abs() <= const Duration(seconds: 10);
      });
  final seen = {...ids};
  final found = <Track>[];
  for (final t in online) {
    if (!t.isPlayable || !seen.add(t.id) || there(t)) continue;
    (known[name(t)] ??= []).add(t.duration);
    found.add(t);
  }
  return found;
}

/// "New folder": asks for a name. Null if cancelled.
Future<PlaylistFolder?> newPlaylistFolder(BuildContext context) async {
  final user = context.read<UserLibrary>();
  final name = await askName(context, title: 'New folder', hint: 'Folder name');
  return name == null || name.trim().isEmpty ? null : user.createFolder(name);
}

Future<void> movePlaylistToFolder(BuildContext context, Playlist pl) async {
  final user = context.read<UserLibrary>();
  const none = 'none', create = 'new';
  final choice = await showDialog<Object>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(tr('Move to folder')),
      children: [
        for (final f in user.folders)
          if (f.id != pl.folder)
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, f), child: Text(f.name)),
        if (user.folderOf(pl) != null)
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, none), child: Text(tr('Remove from folder'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, create), child: Text(tr('New folder'))),
      ],
    ),
  );
  if (choice == none) user.moveToFolder(pl, null);
  if (choice case final PlaylistFolder f) user.moveToFolder(pl, f);
  if (choice == create && context.mounted) {
    if (await newPlaylistFolder(context) case final f?) user.moveToFolder(pl, f);
  }
}

/// Rename or delete a folder. Deleting keeps its playlists. A right-click
/// passes where it was, [at].
Future<void> showFolderMenu(BuildContext context, PlaylistFolder folder, {Offset? at}) {
  final user = context.read<UserLibrary>();
  Future<void> rename() async {
    final name = await askName(context, title: 'Rename folder', hint: 'Folder name', initial: folder.name);
    if (name != null) user.renameFolder(folder, name);
  }

  if (at != null || desktopMenus) {
    return showPointerMenu(context, at ?? pointerSpot(context), [
      (Icons.edit_outlined, tr('Rename folder'), rename),
      (Icons.delete_outline_rounded, tr('Delete folder'), () => confirmDeleteFolder(context, folder)),
    ]);
  }
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        ListTile(
          leading: const Icon(Icons.edit_outlined),
          title: Text(tr('Rename folder')),
          onTap: () {
            Navigator.pop(sheet);
            rename();
          },
        ),
        ListTile(
          leading: const Icon(Icons.delete_outline_rounded),
          title: Text(tr('Delete folder')),
          subtitle: Text(tr('Its playlists stay in your library')),
          onTap: () {
            Navigator.pop(sheet);
            confirmDeleteFolder(context, folder);
          },
        ),
      ]),
    ),
  );
}

/// Asks, then deletes [pl]. Returns true if it was deleted.
Future<void> confirmDeleteFolder(BuildContext context, PlaylistFolder folder) async {
  final user = context.read<UserLibrary>();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Delete “{0}”?', [folder.name])),
      content: Text(tr('Its playlists stay in your library')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'))),
      ],
    ),
  );
  if (ok == true) user.deleteFolder(folder);
}

Future<bool> confirmDeletePlaylist(BuildContext context, Playlist pl) async {
  final user = context.read<UserLibrary>();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Delete “{0}”?', [pl.name])),
      content: Text(tr('This deletes the playlist. The songs stay in your library.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Delete'))),
      ],
    ),
  );
  if (ok != true) return false;
  user.deletePlaylist(pl);
  if (context.mounted) toast(context, tr('Deleted “{0}”', [pl.name]));
  return true;
}

/// Turns "available offline" on or off (asks before removing downloads).
Future<void> setPlaylistOffline(BuildContext context, Playlist pl, bool on) async {
  if (on && context.read<SettingsService>().offlineMode) {
    toast(context, tr('Turn off Offline mode to download songs'));
    return;
  }
  final user = context.read<UserLibrary>();
  if (!on) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Remove downloads?')),
        content: Text(
            tr('Its songs that aren’t liked or in another offline playlist or album will be deleted from this device. They stay here and can still stream.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (ok != true) return;
  }
  user.setOffline(pl, on);
  if (on && context.mounted) toast(context, tr('Downloading “{0}”', [pl.id == UserLibrary.episodesId ? tr('Your Episodes') : pl.name]));
}

/// Asks for a picture and which square of it to use. Null when given up.
Future<Uint8List?> pickPhoto(BuildContext context) async {
  try {
    final f = await FilePicker.pickFile(type: FileType.image, dialogTitle: tr('Choose a photo'));
    if (f == null) return null;
    final picture = await compute(readPicture, await f.readAsBytes());
    if (picture == null) throw const FormatException();
    if (!context.mounted) return null;
    return await cropPicture(context, picture);
  } catch (e) {
    if (context.mounted) toast(context, tr('Couldn’t open that picture'));
    return null;
  }
}

/// The menu on a picture you chose: 'choose', 'remove' or nothing.
Future<String?> _changeOrRemove(BuildContext context, Offset at) => showMenu<String>(
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(value: 'choose', child: Text(tr('Change photo'))),
        PopupMenuItem(value: 'remove', child: Text(tr('Remove photo'))),
      ],
    );

/// A genre's picture on its page: yours, else one made from its songs. Click
/// it to choose another, as with a playlist.
class EditableGenreCover extends StatelessWidget {
  const EditableGenreCover({super.key, required this.genre, required this.tracks});
  final String genre;
  final List<Track> tracks;

  @override
  Widget build(BuildContext context) {
    final key = genreCoverKey(genre);
    final own = context.select((UserLibrary u) => u.coverPath(key));
    Future<void> edit(Offset at) async {
      final user = context.read<UserLibrary>();
      if (own != null) {
        final v = await _changeOrRemove(context, at);
        if (v == 'remove') user.removeCover(key);
        if (v != 'choose' || !context.mounted) return;
      }
      final bytes = await pickPhoto(context);
      if (bytes != null) await user.setCover(key, bytes);
    }

    return Tooltip(
      message: tr('Choose photo'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTapUp: (d) => edit(d.globalPosition),
          child: own != null
              ? Artwork(file: own, size: 180, radius: 8)
              : TracksCover(tracks: tracks, size: 180, radius: 8, icon: Icons.category_rounded),
        ),
      ),
    );
  }
}

/// Spotify's "Edit details": photo, name and description.
Future<void> editPlaylistDetails(BuildContext context, Playlist pl) =>
    showDialog<void>(context: context, builder: (_) => _EditDetailsDialog(playlist: pl));

class _EditDetailsDialog extends StatefulWidget {
  const _EditDetailsDialog({required this.playlist});
  final Playlist playlist;

  @override
  State<_EditDetailsDialog> createState() => _EditDetailsDialogState();
}

class _EditDetailsDialogState extends State<_EditDetailsDialog> {
  late final _name = TextEditingController(text: widget.playlist.name);
  late final _desc = TextEditingController(text: widget.playlist.description ?? '');

  // Picked but not saved yet; _removePhoto = user chose "Remove photo".
  Uint8List? _newPhoto;
  String _newExt = 'jpg';
  bool _removePhoto = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  bool get _hasPhoto => _newPhoto != null || (widget.playlist.cover != null && !_removePhoto);

  Future<void> _choose() async {
    final bytes = await pickPhoto(context);
    if (bytes == null || !mounted) return;
    setState(() {
      _newPhoto = bytes;
      _newExt = 'jpg';
      _removePhoto = false;
    });
  }

  Future<void> _photoMenu(Offset at) async {
    if (!_hasPhoto) return _choose();
    final v = await _changeOrRemove(context, at);
    if (v == 'choose') await _choose();
    if (v == 'remove') {
      setState(() {
        _newPhoto = null;
        _removePhoto = true;
      });
    }
  }

  Future<void> _save() async {
    final user = context.read<UserLibrary>();
    final pl = widget.playlist;
    setState(() => _saving = true);
    try {
      if (_newPhoto != null) {
        await user.setPlaylistCover(pl, _newPhoto, ext: _newExt);
      } else if (_removePhoto) {
        await user.setPlaylistCover(pl, null);
      }
    } catch (error) {
      logError('Could not save the cover', error);
      if (!mounted) return;
      setState(() => _saving = false);
      toast(context, tr('Couldn’t save the cover'));
      return;
    }
    user.setPlaylistDetails(pl, name: _name.text, description: _desc.text);
    if (mounted) closeOwn(context);
  }

  @override
  Widget build(BuildContext context) {
    const side = 150.0;
    Widget photo;
    if (_newPhoto != null) {
      photo = Artwork(bytes: _newPhoto, size: side, radius: 4);
    } else if (_removePhoto) {
      photo = Artwork(size: side, radius: 4, icon: Icons.queue_music_rounded);
    } else {
      photo = PlaylistCover(playlist: widget.playlist, size: side);
    }
    final picture = GestureDetector(
      onTapUp: (d) => _photoMenu(d.globalPosition),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Stack(alignment: Alignment.center, children: [
          photo,
          Container(
            width: side,
            height: side,
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), borderRadius: coverCorners(context, 4)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.edit_outlined, color: Colors.white, size: 36),
              SizedBox(height: 4),
              Text(tr('Choose photo'), style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
            ]),
          ),
        ]),
      ),
    );
    final fields = Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(
        controller: _name,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: tr('Name'), border: OutlineInputBorder(), isDense: true),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _desc,
        minLines: 3,
        maxLines: 4,
        maxLength: 300,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          labelText: tr('Description'),
          hintText: tr('Add an optional description'),
          border: OutlineInputBorder(),
          isDense: true,
          alignLabelWithHint: true,
        ),
      ),
    ]);
    return AlertDialog(
      title: Text(tr('Edit details')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: LayoutBuilder(builder: (context, c) {
            // Side by side like Spotify desktop; stacked on narrow phones.
            if (c.maxWidth >= 400) {
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                picture,
                const SizedBox(width: 16),
                Expanded(child: fields),
              ]);
            }
            return Column(mainAxisSize: MainAxisSize.min, children: [picture, const SizedBox(height: 16), fields]);
          }),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(
          onPressed: _saving || _name.text.trim().isEmpty ? null : _save,
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}

/// Turns downloading Liked Songs on or off, after a warning (used by the
/// Liked Songs page and Settings).
Future<void> setLikedDownloads(BuildContext context, bool on) async {
  final settings = context.read<SettingsService>();
  final user = context.read<UserLibrary>();
  final dl = context.read<DownloadService>();
  if (on && settings.offlineMode) {
    toast(context, tr('Turn off Offline mode to download songs'));
    return;
  }
  if (on) {
    final missing = user.likedNotDownloaded;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Download Liked Songs?')),
        content: Text([
          tr('Songs you like will be downloaded to this device, and unliking a song deletes its download.'),
          if (missing.isNotEmpty)
            tr('{0} you already liked will be downloaded now. This uses storage and data.', [songCountText(missing.length)]),
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Download'))),
        ],
      ),
    );
    if (ok != true) return;
    settings.downloadLiked = true;
    for (final t in missing) {
      dl.download(t, settings.downloadFolder);
    }
    if (context.mounted) toast(context, missing.isEmpty ? tr('Liked Songs will be downloaded') : tr('Downloading {0}', [songCountText(missing.length)]));
    return;
  }
  final downloaded = user.likedOnlyDownloads.length;
  var delete = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(tr('Stop downloading Liked Songs?')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Songs you like from now on won’t be downloaded; they’ll stream instead and need a connection.')),
          if (downloaded > 0)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: delete,
              onChanged: (v) => setState(() => delete = v ?? false),
              title: Text(tr('Also delete the {0} already downloaded', [songCountText(downloaded)])),
              subtitle: Text(tr('They stay liked. Songs in a downloaded playlist or album are kept.')),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Turn off'))),
        ],
      ),
    ),
  );
  if (ok != true) return;
  settings.downloadLiked = false;
  final removed = delete ? user.deleteLikedDownloads() : 0;
  if (context.mounted) {
    toast(context, removed > 0 ? tr('Deleted {0} from this device', [songCountText(removed)]) : tr('Liked Songs won’t be downloaded'));
  }
}
