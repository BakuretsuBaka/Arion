import '../ui/widgets/artist_links.dart';
import 'track.dart';

/// Who an album is by, from its songs: whoever leads at least half of them,
/// else the leads of a shared record, most songs first. Null for a compilation
/// of many.
String? albumArtists(List<Track> tracks) {
  final count = <String, int>{};
  for (final t in tracks) {
    final lead = creditParts(t.artist).where((p) => p.isName).firstOrNull?.text.trim();
    if (lead != null && lead != 'Unknown artist') count[lead] = (count[lead] ?? 0) + 1;
  }
  if (count.isEmpty) return null;
  final names = count.keys.toList()..sort((a, b) => count[b]!.compareTo(count[a]!));
  if (count[names.first]! * 2 > tracks.length) return names.first;
  return names.length <= 3 ? names.join(', ') : null;
}

/// Whether [line], named as the artist of a compilation with these songs, is
/// only someone on a few of them: what the page was opened with, not who the
/// album is by.
bool isGuestOf(String line, List<Track> tracks) {
  Set<String> names(String artist) => {for (final part in creditParts(artist)) if (part.isName) part.text.trim().toLowerCase()};
  final credits = [for (final t in tracks) names(t.artist)];
  final named = names(line);
  return named.isNotEmpty && named.every((name) {
    final on = credits.where((song) => song.contains(name)).length;
    return on > 0 && on * 2 < tracks.length;
  });
}

/// Whether so many lead these songs that no one is its artist.
bool isCompilation(List<Track> tracks) =>
    albumArtists(tracks) == null && tracks.any((t) => t.artist != 'Unknown artist');
