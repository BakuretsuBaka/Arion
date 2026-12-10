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
