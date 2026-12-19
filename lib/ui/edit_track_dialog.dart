import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../core/genres.dart';
import '../services/genre_lookup.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/library.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/track_metadata.dart';
import '../services/user_library.dart';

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
  late final _title = TextEditingController(text: widget.track.title);
  late final _artist = TextEditingController(text: widget.track.artist);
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
    setState(() {
      _saving = true;
      _error = null;
    });
    if (widget.appOnly) {
      user.editInApp(track.id, title: title, artist: artist, album: album, genres: genres);
      player.refreshTrack(user.resolve(track.copyWith(title: title, artist: artist, album: album, genres: genres)));
      if (mounted) Navigator.pop(context);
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
      user.updateTrack(updated);
      player.refreshTrack(user.resolve(updated));
      await library.scan([...settings.libraryFolders, settings.downloadFolder]);
      if (mounted) Navigator.pop(context);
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
