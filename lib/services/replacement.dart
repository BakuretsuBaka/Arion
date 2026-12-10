import '../core/track.dart';
import '../sources/source.dart';
import 'song_match.dart';

/// The same recording on another source, for a song its own source can't
/// play. Playing the wrong thing is worse than an error, so this is much
/// stricter than a playlist import: title and main artist have to match, and
/// the length too where both are known.
Future<Track?> findReplacement(Track song, Iterable<OnlineSource> sources) async {
  final artist = song.artist.split(RegExp(r'[,;&]| feat\.? | ft\.? ', caseSensitive: false)).first.trim();
  if (artist.isEmpty || artist == 'Unknown artist' || song.title.trim().isEmpty) return null;
  final query = '$artist - ${song.title}';
  final found = await findSong(
    query,
    [for (final s in sources) if (s.streamable && s.id != song.origin.name) s],
    duration: song.duration,
  );
  if (found == null || found.uri == song.uri) return null;
  final wanted = song.duration, length = found.duration;
  if (wanted != null && length != null && (wanted - length).abs() > const Duration(seconds: 7)) return null;
  return matchScore(query, found, duration: wanted) >= 0.9 ? found : null;
}
