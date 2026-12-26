import 'dart:io';

import '../core/track.dart';
import '../core/upload_title.dart';
import 'library.dart';
import 'settings.dart';
import 'track_metadata.dart';
import 'user_library.dart';

/// A file's title, artist and album as Arion shows them with the cleanup
/// settings; the album only where it changes. Null when nothing differs.
({String title, String artist, String? album})? cleanedTags(Track t) {
  if (t.rawArtist == 'Unknown artist') return null;
  // "Artist - Song" as a file's title, when it names the file's own artist.
  final named = UploadTitle.naming(t.rawTitle, t.rawArtist) ?? UploadTitle.naming(t.rawTitle, Track.primaryArtist(t.rawArtist));
  // A dash with more to it than the artist's name stays where it is.
  final song = named == null
      ? t
      : t.copyWith(title: UploadTitle.clean(named.$2), artist: named.$1.length > t.rawArtist.length ? named.$1 : t.rawArtist);
  final album = song.shownAlbum == t.album ? null : song.shownAlbum;
  if (song.title == t.rawTitle && song.artist == t.rawArtist && album == null) return null;
  return (title: song.title, artist: song.artist, album: album);
}

/// Your music files and downloads that have such tags to write.
List<Track> filesToClean(LibraryService library) => [
  for (final t in library.files)
    if (t.path != null && TrackMetadata.editable(t.path!) && cleanedTags(t) != null && File(t.path!).existsSync()) t,
];

/// While "Write the cleaned names into my files" is on, keeps files up with
/// what Arion shows: the ones there are, and those that arrive later.
class CleanNames {
  CleanNames(this.library, this.user, this.settings);
  final LibraryService library;
  final UserLibrary user;
  final SettingsService settings;

  /// Told how many files were rewritten.
  void Function(int count)? onWritten;

  bool _running = false;

  /// Files that couldn't be written, not tried again until Arion restarts.
  final _failed = <String>{};

  Future<void> run() async {
    if (_running || !settings.cleanNamesInFiles || library.scanning) return;
    _running = true;
    var written = 0;
    try {
      for (final t in filesToClean(library)) {
        // Switched off meanwhile: the rest stays as it is.
        if (!settings.cleanNamesInFiles) break;
        final tags = cleanedTags(t);
        if (tags == null || _failed.contains(t.path)) continue;
        try {
          await TrackMetadata.write(t.path!, title: tags.title, artist: tags.artist, album: tags.album);
          final kept = user.stored(t.id);
          if (kept != null) user.updateTrack(kept.copyWith(title: tags.title, artist: tags.artist, album: tags.album));
          written++;
        } catch (_) {
          _failed.add(t.path!);
        }
      }
    } finally {
      _running = false;
    }
    if (written == 0) return;
    onWritten?.call(written);
    await library.scan([...settings.libraryFolders, settings.downloadFolder]);
  }
}
