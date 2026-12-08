import 'dart:async';

import '../core/track.dart';
import '../sources/source.dart';

/// Finds the song a radio station says is on air ("Artist - Title") among
/// the online sources, for saving it with one tap.
///
/// Station titles are loose: the order can be "Title - Artist", and there
/// can be extra text. A result only counts when its title and artist really
/// match, and covers, remixes and live versions lose unless the station's
/// title asks for them.
Future<Track?> findOnAirSong(String onAir, Iterable<OnlineSource> sources) async {
  final q = onAir.trim();
  if (q.isEmpty) return null;
  final lists = await Future.wait([
    for (final s in sources)
      s
          .search(q)
          .timeout(const Duration(seconds: 12))
          .then((r) => [for (final x in r) if (x.kind == ResultKind.track && x.track?.isPlayable == true) x.track!])
          .catchError((Object _) => <Track>[]),
  ]);
  return bestMatch(q, [for (final l in lists) ...l]);
}

/// Looks [query] ("Artist - Title") up one source at a time, best source
/// first, and stops at the first source with a confident match. Used for
/// playlist imports: thousands of songs, so asking every source about every
/// song (and starting a yt-dlp process per SoundCloud search) would be slow
/// and get Arion rate-limited. Slower sources go last in [sources] and are
/// only asked when the others don't have the song.
Future<Track?> findSong(String query, List<OnlineSource> sources, {double confident = 0.9}) async {
  final q = query.trim();
  if (q.isEmpty) return null;
  final seen = <Track>[];
  for (final s in sources) {
    try {
      final r = await s.search(q).timeout(const Duration(seconds: 12));
      final tracks = [for (final x in r) if (x.kind == ResultKind.track && x.track?.isPlayable == true) x.track!];
      final best = bestMatch(q, tracks);
      if (best != null && matchScore(q, best) >= confident) return best;
      seen.addAll(tracks);
    } catch (_) {
      // That source is down or slow; try the next one.
    }
  }
  return bestMatch(q, seen);
}

/// The best match for [onAir] among [candidates], or null when none is
/// close enough. Earlier candidates win ties.
Track? bestMatch(String onAir, List<Track> candidates) {
  Track? best;
  var bestScore = 0.0;
  for (final t in candidates) {
    final s = matchScore(onAir, t);
    if (s > bestScore) {
      best = t;
      bestScore = s;
    }
  }
  return bestScore >= 0.7 ? best : null;
}

const _versionWords = ['remix', 'live', 'cover', 'karaoke', 'instrumental', 'acoustic', 'sped up', 'slowed', 'nightcore', 'mix'];
final _versionPatterns = [for (final w in _versionWords) RegExp('\\b$w\\b')];

/// 0 (unrelated) … 1 (same title and artist).
double matchScore(String onAir, Track t) {
  final title = _words(t.title);
  final artist = _words(t.artist);
  if (title.isEmpty) return 0;
  final parts = onAir.split(RegExp(r'\s+[-–—|]\s+'));
  double score;
  if (parts.length >= 2) {
    final a = _words(parts.first), b = _words(parts.sublist(1).join(' '));
    // "Artist - Title" or "Title - Artist".
    double pair(Set<String> artistPart, Set<String> titlePart) =>
        0.6 * _similar(titlePart, title) + 0.4 * _cover(artistPart, artist);
    score = [pair(a, b), pair(b, a)].reduce((x, y) => x > y ? x : y);
  } else {
    // No separator: every word of the song should be in the station's text.
    final all = _words(onAir);
    score = _cover({...title, ...artist}, all) * _cover(title, all);
  }
  // A cover / remix / live version when the station didn't say so.
  final asked = onAir.toLowerCase();
  final full = '${t.title} ${t.album}'.toLowerCase();
  for (final w in _versionPatterns) {
    if (w.hasMatch(full) && !w.hasMatch(asked)) {
      score -= 0.3;
      break;
    }
  }
  return score;
}

/// Lowercase words, without brackets like "(2009 Remaster)" or "[Explicit]".
Set<String> _words(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[\(\[][^\)\]]*(remaster|explicit|official|audio|video|lyrics|version|radio edit)[^\)\]]*[\)\]]'), ' ')
    .replaceAll(RegExp(r'\b(feat|ft)\.?\b.*'), ' ')
    .replaceAll('&', ' ')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .split(' ')
    .where((w) => w.isNotEmpty && w != 'the' && w != 'and' && w != 'x')
    .toSet();

/// Same words both ways (titles must match closely).
double _similar(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final common = a.intersection(b).length;
  return common / (a.length > b.length ? a.length : b.length);
}

/// How much of [part] is in [whole] (an artist list may name more people).
double _cover(Set<String> part, Set<String> whole) {
  if (part.isEmpty || whole.isEmpty) return 0;
  return part.intersection(whole).length / part.length;
}
