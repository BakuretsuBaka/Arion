import 'dart:io';

import '../core/track.dart';
import 'track_metadata.dart';

/// What [writeFoundGenres] did.
class GenreWriteResult {
  int written = 0;

  /// Songs nothing was found for.
  int none = 0;
  int failed = 0;
}

/// The songs whose file names no genre and can take one.
List<Track> songsNeedingGenres(Iterable<Track> tracks) => [
  for (final t in tracks)
    if (t.isLocal && t.genres.isEmpty && t.path != null && TrackMetadata.editable(t.path!) && File(t.path!).existsSync()) t,
];

/// Writes a genre into each of [songs] that has none in its file, as found by
/// [genresFor]. A file that names a genre is never changed.
Future<GenreWriteResult> writeFoundGenres(
  List<Track> songs, {
  required Future<List<String>> Function(Track) genresFor,
  void Function(int done)? onProgress,
  bool Function()? cancelled,
}) async {
  final result = GenreWriteResult();
  var done = 0;
  for (final t in songs) {
    if (cancelled?.call() ?? false) break;
    try {
      final found = await genresFor(t);
      if (found.isEmpty) {
        result.none++;
      } else if (await TrackMetadata.addGenres(t.path!, found)) {
        result.written++;
      }
    } catch (_) {
      result.failed++;
    }
    onProgress?.call(++done);
  }
  return result;
}
