import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../core/genres.dart';
import '../services/genre_lookup.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/library.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/track_metadata.dart';
import 'playlist_actions.dart' show pickPhoto;
import 'widgets/artwork.dart';
import 'widgets/track_actions.dart' show shareUpload, toast;
import '../services/user_library.dart';
import 'widgets/tab_shell.dart';

/// [appOnly]: the file can't be written to, so the changes are kept in Arion.
Future<void> editTrackMetadata(
  BuildContext context,
  Track track,
  String path, {
  bool appOnly = false,
}) => showDialog<void>(
  context: context,
  builder: (_) => _EditTrackDialog(track: track, path: path, appOnly: appOnly),
);

class _EditTrackDialog extends StatefulWidget {
  const _EditTrackDialog({required this.track, required this.path, required this.appOnly});

  final Track track;
  final String path;
  final bool appOnly;

  @override
  State<_EditTrackDialog> createState() => _EditTrackDialogState();
}

class _EditTrackDialogState extends State<_EditTrackDialog> {
  late final _title = TextEditingController(text: widget.track.rawTitle);
  late final _artist = TextEditingController(text: widget.track.rawArtist);
  late final _album = TextEditingController(text: widget.track.album);
  // The song's own genres, else the ones found for it online, which is what
  // the rest of the app shows too.
  late final _shownGenres = cleanGenres(widget.track.genres.isNotEmpty ? widget.track.genres : GenreLookup.genresOf(widget.track));
  late final _genres = TextEditingController(text: _shownGenres.join(', '));
  final _form = GlobalKey<FormState>();
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final user = context.read<UserLibrary>();
    final library = context.read<LibraryService>();
    final player = context.read<PlayerService>();
    final settings = context.read<SettingsService>();
    final title = _title.text.trim(),
        artist = _artist.text.trim(),
        album = _album.text.trim();
    final track = widget.track;
    // Left as it was, the file's own genre tag isn't rewritten.
    final genres = cleanGenres(_genres.text.split(RegExp(r'[,;/|\n]')));
    final genresChanged = !listEquals(genres, _shownGenres);
    // A link from an upload gives the file as it was then.
    final uploaded = !widget.appOnly &&
        settings.localLinkHours != 0 &&
        user.ownLink(track.id) == null &&
        user.uploadLink(track.id) != null &&
        (title != track.rawTitle || artist != track.rawArtist || album != track.album || genresChanged);
    final root = Navigator.of(context, rootNavigator: true).context;
    setState(() {
      _saving = true;
      _error = null;
    });
    if (track.remix != null) {
      // A remix is Arion's own: its tags change in it, never in the original.
      // Changes an earlier version kept beside it would hide these.
      final beside = user.hasAppEdit(track.id);
      final updated = (user.stored(track.id) ?? track).copyWith(
        title: title,
        artist: artist,
        album: album,
        genres: genresChanged || beside ? genres : null,
      );
      if (beside) user.undoAppEdit(track.id);
      user.saveRemix(updated);
      player.refreshTrack(user.resolve(updated));
      if (mounted) closeOwn(context);
      return;
    }
    if (widget.appOnly) {
      user.editInApp(track.id, title: title, artist: artist, album: album, genres: genres, was: track);
      player.refreshTrack(user.resolve(track.copyWith(title: title, artist: artist, album: album, genres: genres)));
      if (mounted) closeOwn(context);
      return;
    }
    try {
      await TrackMetadata.write(
        widget.path,
        title: title,
        artist: artist,
        album: album,
        genres: genresChanged ? genres : null,
      );
      final updated = (user.stored(track.id) ?? track).copyWith(
        title: title,
        artist: artist,
        album: album,
        genres: genresChanged ? genres : null,
      );
      user.noteFileEdit(updated, genres: genresChanged ? genres : null);
      player.refreshTrack(user.resolve(updated));
      await library.scan([...settings.libraryFolders, settings.downloadFolder]);
      if (mounted) closeOwn(context);
      if (uploaded && root.mounted) await shareUpload(root, user.resolve(updated), again: true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = tr('Could not save tags: {0}', [error]);
      });
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _album.dispose();
    _genres.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(tr('Edit song metadata')),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (label, controller) in [
                  ('Title', _title),
                  ('Artist', _artist),
                  ('Album', _album),
                ])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      controller: controller,
                      enabled: !_saving,
                      decoration: InputDecoration(labelText: tr(label)),
                      validator: (value) =>
                          value == null || value.trim().isEmpty
                          ? tr('Enter a value')
                          : null,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: TextFormField(
                    controller: _genres,
                    enabled: !_saving,
                    decoration: InputDecoration(labelText: tr('Genres'), helperText: tr('Separate them with commas')),
                  ),
                ),
                if (widget.appOnly)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      tr('Arion can’t write tags into {0} files, so these changes stay in Arion.', [p.extension(widget.path).replaceFirst('.', '').toUpperCase()]),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        if (widget.appOnly && context.read<UserLibrary>().hasAppEdit(widget.track.id))
          TextButton(
            onPressed: _saving
                ? null
                : () {
                    final user = context.read<UserLibrary>();
                    user.undoAppEdit(widget.track.id);
                    // Also where it is queued or playing.
                    final plain = context.read<LibraryService>().byId(widget.track.id);
                    if (plain != null) context.read<PlayerService>().refreshTrack(plain);
                    Navigator.pop(context);
                  },
            child: Text(tr('Undo changes')),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(tr('Save')),
        ),
      ],
    ),
  );
}

/// Sets the artist, album or genres of several songs at once. [songs] are those
/// with a file, each with it; [without] is how many picked had none.
Future<void> editManyMetadata(BuildContext context, List<(Track, String)> songs, {int without = 0}) => showDialog<void>(
  context: context,
  builder: (_) => _EditManyDialog(songs: songs, without: without, messenger: ScaffoldMessenger.of(context)),
);

/// An album's name and cover, changed for all of [songs] at once; each comes
/// with its file, or '' without one. Returns the new name when it changed;
/// [onUndo] is told when that is taken back.
Future<String?> editAlbum(BuildContext context, String name, List<(Track, String)> songs, {VoidCallback? onUndo}) => showDialog<String>(
      context: context,
      builder: (_) => _EditAlbumDialog(name: name, songs: songs, messenger: ScaffoldMessenger.of(context), onUndo: onUndo),
    );

class _EditAlbumDialog extends StatefulWidget {
  const _EditAlbumDialog({required this.name, required this.songs, required this.messenger, this.onUndo});
  final VoidCallback? onUndo;
  final String name;
  final List<(Track, String)> songs;
  final ScaffoldMessengerState messenger;

  @override
  State<_EditAlbumDialog> createState() => _EditAlbumDialogState();
}

class _EditAlbumDialogState extends State<_EditAlbumDialog> {
  late final _name = TextEditingController(text: widget.name);
  Uint8List? _picked;
  bool _remove = false;
  bool _saving = false;

  List<String> get _ids => [for (final (t, _) in widget.songs) t.id];

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final user = context.read<UserLibrary>();
    final save = _Saver(user, context.read<LibraryService>(), context.read<PlayerService>(), context.read<SettingsService>());
    final player = context.read<PlayerService>();
    final library = context.read<LibraryService>();
    final name = _name.text.trim();
    final renamed = name.isNotEmpty && name != widget.name;
    final onUndo = widget.onUndo;
    setState(() => _saving = true);
    if (_picked case final bytes?) {
      try {
        await user.setAlbumCover(_ids, bytes);
      } catch (error) {
        logError('Could not save the cover', error);
        if (mounted) {
          setState(() => _saving = false);
          toast(context, tr('Couldn’t save the cover'));
        }
        return;
      }
    } else if (_remove) {
      user.removeAlbumCover(_ids);
    }
    if (_picked != null || _remove) {
      // What is queued gets the picture too, or its own back.
      for (final (t, _) in widget.songs) {
        player.refreshTrack(library.resolve(t));
      }
    }
    if (renamed) {
      final before = <_Tags>[for (final (t, path) in widget.songs) (track: t, path: path, artist: t.rawArtist, album: t.album, genres: null)];
      final (first, _) = widget.songs.first;
      final saved = user.savedAlbum(UserLibrary.albumSaveKey(first));
      final done = await save.write([for (final (t, path) in widget.songs) (track: t, path: path, artist: t.rawArtist, album: name, genres: null)]);
      if (saved != null && done.isNotEmpty) user.renameSavedAlbum(saved.id, first.copyWith(album: name), name);
      final failed = before.length - done.length;
      widget.messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          persist: false,
          content: Text(failed == 0 ? tr('Changed {0}', [songCountText(done.length)]) : tr('Changed {0}; {1} could not be saved', [songCountText(done.length), songCountText(failed)])),
          action: done.isEmpty
              ? null
              : SnackBarAction(
                  label: tr('Undo'),
                  onPressed: () {
                    if (saved != null) user.renameSavedAlbum(saved.id, first, saved.name);
                    onUndo?.call();
                    save.write([for (final old in before) if (done.contains(old.track.id)) old]);
                  }),
        ));
    }
    if (mounted) closeOwn(context, renamed ? name : null);
  }

  @override
  Widget build(BuildContext context) {
    final user = context.read<UserLibrary>();
    final chosen = _ids.map(user.albumCoverPath).nonNulls.firstOrNull;
    final (first, _) = widget.songs.first;
    final Widget cover = _picked != null
        ? Image.memory(_picked!, width: 160, height: 160, fit: BoxFit.cover)
        : _remove
            // As it was: the song's own, without the choice.
            ? Artwork(url: first.artUrl, bytes: first.artBytes, file: first.artPath == chosen ? null : first.artPath, size: 160, radius: 8)
            : Artwork(track: first, url: first.artUrl, size: 160, radius: 8);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(tr('Edit album')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ClipRRect(borderRadius: coverCorners(context, 8), child: cover),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                TextButton(
                  onPressed: _saving
                      ? null
                      : () async {
                          final bytes = await pickPhoto(context);
                          if (bytes != null && mounted) {
                            setState(() {
                              _picked = bytes;
                              _remove = false;
                            });
                          }
                        },
                  child: Text(tr('Choose photo')),
                ),
                if (_picked != null || chosen != null && !_remove)
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                              _picked = null;
                              _remove = chosen != null;
                            }),
                    child: Text(tr('Remove photo')),
                  ),
              ]),
              const SizedBox(height: 8),
              TextField(
                controller: _name,
                enabled: !_saving,
                decoration: InputDecoration(labelText: tr('Album'), floatingLabelBehavior: FloatingLabelBehavior.always),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: _saving ? null : _save, child: Text(tr('Save'))),
        ],
      ),
    );
  }
}

/// What one song is given.
typedef _Tags = ({Track track, String path, String artist, String album, List<String>? genres});

class _EditManyDialog extends StatefulWidget {
  const _EditManyDialog({required this.songs, required this.without, required this.messenger});
  final List<(Track, String)> songs;
  final int without;
  final ScaffoldMessengerState messenger;

  @override
  State<_EditManyDialog> createState() => _EditManyDialogState();
}

class _EditManyDialogState extends State<_EditManyDialog> {
  /// What every song has in common, or empty.
  String _shared(String Function(Track) of) {
    final values = {for (final (t, _) in widget.songs) of(t)};
    return values.length == 1 && !values.single.startsWith('Unknown ') ? values.single : '';
  }

  late final _was = [
    _shared((t) => t.rawArtist),
    _shared((t) => t.album),
    _shared((t) => cleanGenres(t.genres).join(', ')),
  ];
  late final _fields = [for (final value in _was) TextEditingController(text: value)];
  bool _saving = false;

  /// The text typed over a field's first value, or null to leave it be.
  String? _typed(int i) {
    final text = _fields[i].text.trim();
    return text.isEmpty || text == _was[i] ? null : text;
  }

  Future<void> _save() async {
    final artist = _typed(0), album = _typed(1), genres = _typed(2);
    if (artist == null && album == null && genres == null) return Navigator.pop(context);
    final save = _Saver(context.read<UserLibrary>(), context.read<LibraryService>(), context.read<PlayerService>(), context.read<SettingsService>());
    final wanted = genres == null ? null : cleanGenres(genres.split(RegExp(r'[,;/|\n]')));
    final before = <_Tags>[
      for (final (t, path) in widget.songs) (track: t, path: path, artist: t.rawArtist, album: t.album, genres: wanted == null ? null : t.genres),
    ];
    setState(() => _saving = true);
    final done = await save.write([
      for (final (t, path) in widget.songs) (track: t, path: path, artist: artist ?? t.rawArtist, album: album ?? t.album, genres: wanted),
    ]);
    if (mounted) closeOwn(context);
    final failed = before.length - done.length;
    widget.messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        persist: false,
        content: Text(failed == 0 ? tr('Changed {0}', [songCountText(done.length)]) : tr('Changed {0}; {1} could not be saved', [songCountText(done.length), songCountText(failed)])),
        action: done.isEmpty
            ? null
            : SnackBarAction(label: tr('Undo'), onPressed: () => save.write([for (final old in before) if (done.contains(old.track.id)) old])),
      ));
  }

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(tr('Edit {0}', [songCountText(widget.songs.length)])),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final (i, label) in ['Artist', 'Album', 'Genres'].indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: TextField(
                    controller: _fields[i],
                    enabled: !_saving,
                    decoration: InputDecoration(labelText: tr(label), hintText: _was[i].isEmpty ? tr('Each keeps its own') : null, floatingLabelBehavior: FloatingLabelBehavior.always),
                  ),
                ),
              Text(tr('Only what you change is saved.'), style: small),
              if (widget.without > 0) Text(tr('Left as they are, having no file: {0}', [songCountText(widget.without)]), style: small),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: _saving ? null : _save, child: Text(tr('Save'))),
        ],
      ),
    );
  }
}

/// Writes tags into files, or keeps them in Arion where a file can't take
/// them. Holds the services, so Undo works after the dialog has gone.
class _Saver {
  _Saver(this.user, this.library, this.player, this.settings);
  final UserLibrary user;
  final LibraryService library;
  final PlayerService player;
  final SettingsService settings;

  /// The ids of the songs that were saved.
  Future<Set<String>> write(List<_Tags> songs) async {
    final done = <String>{};
    for (final (:track, :path, :artist, :album, :genres) in songs) {
      final changed = track.copyWith(artist: artist, album: album, genres: genres);
      if (track.remix != null) {
        // A remix is Arion's own: its tags change in it, never in the original.
        final updated = (user.stored(track.id) ?? track).copyWith(title: track.rawTitle, artist: artist, album: album, genres: genres ?? track.genres);
        user.undoAppEdit(track.id);
        user.saveRemix(updated);
        player.refreshTrack(user.resolve(updated));
        done.add(track.id);
        continue;
      }
      if (!TrackMetadata.editable(path)) {
        user.editInApp(track.id, title: track.rawTitle, artist: artist, album: album, genres: genres ?? track.genres, was: track);
        player.refreshTrack(user.resolve(changed));
        done.add(track.id);
        continue;
      }
      try {
        await TrackMetadata.write(path, title: track.rawTitle, artist: artist, album: album, genres: genres);
        final updated = (user.stored(track.id) ?? track).copyWith(artist: artist, album: album, genres: genres);
        user.noteFileEdit(updated, genres: genres);
        player.refreshTrack(user.resolve(updated));
        done.add(track.id);
      } catch (error) {
        logError('Could not save tags', error);
      }
    }
    await library.scan([...settings.libraryFolders, settings.downloadFolder]);
    return done;
  }
}
