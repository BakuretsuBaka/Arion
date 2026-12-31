import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/tr.dart';
import '../services/genre_lookup.dart';
import '../services/library.dart';
import '../services/settings.dart';
import '../services/write_genres.dart';
import 'widgets/track_actions.dart' show toast;
import 'widgets/tab_shell.dart';

/// Settings → "Write found genres into my files": asks first, then fills in
/// the genre of the songs whose files name none.
Future<void> writeGenresIntoFiles(BuildContext context) async {
  final library = context.read<LibraryService>();
  final settings = context.read<SettingsService>();
  final songs = songsNeedingGenres(library.tracks);
  if (songs.isEmpty) {
    toast(context, tr('No song needs a genre written'));
    return;
  }
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('Write found genres into your files?')),
      content: Text(tr(
        'Songs with no genre in their file: {0}. Arion looks up each one online (Deezer and Apple, which are sent the artist and title) and writes what it finds into the file. A file that already has a genre is never changed. A found genre can be wrong; Edit metadata changes it.',
        ['${songs.length}'],
      )),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Write genres'))),
      ],
    ),
  );
  if (go != true || !context.mounted) return;

  final done = ValueNotifier<int>(0);
  var stop = false;
  final lookup = GenreLookup.shared;
  final working = writeFoundGenres(
    songs,
    genresFor: (t) async => lookup == null ? GenreLookup.genresOf(t) : await lookup.ensure(t),
    onProgress: (n) => done.value = n,
    cancelled: () => stop,
  );
  final dialog = DialogRoute<void>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: null),
    barrierDismissible: false,
    settings: TabShell.stays,
    // Back stops it, like the button; the dialog closes once it has stopped.
    builder: (context) => PopScope(canPop: false, onPopInvokedWithResult: (didPop, _) {
      if (!didPop) stop = true;
    }, child: AlertDialog(
      content: ValueListenableBuilder<int>(
        valueListenable: done,
        builder: (context, n, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Writing genres… {0} of {1}', ['$n', '${songs.length}'])),
          const SizedBox(height: 16),
          LinearProgressIndicator(value: songs.isEmpty ? null : n / songs.length),
        ]),
      ),
      actions: [TextButton(onPressed: () => stop = true, child: Text(tr('Stop')))],
    )),
  );
  unawaited(wholeScreen(context).push(dialog));
  final result = await working;
  // Not whatever has opened over it, such as the large player from a link.
  closeRoute<void>(dialog);
  if (result.written > 0) await library.scan([...settings.libraryFolders, settings.downloadFolder]);
  if (!context.mounted) return;
  toast(
    context,
    result.none > 0
        ? tr('Wrote genres into {0} songs, {1} had none to find', ['${result.written}', '${result.none}'])
        : tr('Wrote genres into {0} songs', ['${result.written}']),
  );
}
