import '../core/isrc.dart';
import 'dart:async';

import '../core/credits.dart';
import '../core/featured.dart';
import '../core/track.dart';
import '../sources/source.dart';

typedef LibrarySongLookup =
    Track? Function(String title, String artist, Duration? duration);

String _recordingName(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

extension LookUpTrack on LibrarySongLookup {
  /// Your song that [t] is.
  Track? ofTrack(Track t) => this(t.rawTitle, t.rawArtist, t.duration);
}

/// A strict local match keeps version words and avoids picking between
/// different editions when there isn't an incoming duration.
LibrarySongLookup librarySongLookup(
  Iterable<Track> tracks, {
  required bool Function(Track) hasFile,
  required bool Function(Track) isLiked,
  bool offline = false,
}) {
  (String, String) key(String title, String artist) =>
      (_recordingName(title), _recordingName(Track.primaryArtist(artist)));
  final index = <(String, String), List<Track>>{}, bare = <(String, String), List<Track>>{};
  for (final track in tracks) {
    if (track.isRadio || track.isPodcast || track.remix != null || !track.isPlayable || (track.origin == TrackOrigin.netease && !hasFile(track))) continue;
    (index[key(track.rawTitle, track.rawArtist)] ??= []).add(track);
    (bare[key(bareTitle(track.rawTitle), track.rawArtist)] ??= []).add(track);
  }
  return (title, artist, duration) {
    final identity = key(title, artist);
    if (identity.$1.isEmpty || identity.$1 == 'unknown' ||
        identity.$2.isEmpty || identity.$2 == 'unknown artist') {
      return null;
    }
    List<Track> fitting(List<Track>? tracks) => [
      for (final track in tracks ?? const <Track>[])
        if ((duration == null || (track.duration != null &&
            (duration - track.duration!).abs() <= const Duration(seconds: 3))) &&
            (!offline || hasFile(track))) track,
    ];
    var found = [
      for (final track in fitting(index[identity]))
        if (sameGuests(title, artist, track.rawTitle, track.rawArtist) != false) track,
    ];
    // The guests are often named elsewhere, or not at all. Without a length to
    // go by, both have to name one.
    if (found.isEmpty) {
      found = [
        for (final track in fitting(bare[key(bareTitle(title), artist)]))
          if (sameGuests(title, artist, track.rawTitle, track.rawArtist) ?? duration != null) track,
      ];
    }
    if (found.length > 1 && duration == null) {
      final first = found.first;
      if (first.album == 'Unknown album' || first.duration == null ||
          found.skip(1).any((track) => track.albumKey != first.albumKey ||
              track.duration == null ||
              (track.duration! - first.duration!).abs() > const Duration(seconds: 3))) {
        return null;
      }
    }
    int rank(Track track) => (hasFile(track) ? 2 : 0) + (isLiked(track) ? 1 : 0);
    Track? best;
    var bestRank = -1;
    for (final track in found) {
      final score = rank(track);
      if (score <= bestRank) continue;
      best = track;
      bestRank = score;
    }
    return best;
  };
}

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
      if (s.suppliesAudio) s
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
///
/// [duration] is the song's length where the other service says it; a
/// result of a clearly different length (live take, extended mix, music
/// video with an intro) then counts less.
///
/// [within] limits the whole search: when it is up, the best match seen so far
/// is the answer, so slow sources at the end can't lose what the others had.
Future<Track?> findSong(String query, List<OnlineSource> sources,
    {double confident = 0.9, Duration? duration, Duration? within, String? isrc, String? album}) async {
  final q = query.trim();
  if (q.isEmpty) return null;
  // Some sources find nothing when the guests are in the search.
  final asked = bareTitle(q);
  final seen = <Track>[];
  final watch = Stopwatch()..start();
  for (final s in sources) {
    if (!s.suppliesAudio) continue;
    var wait = const Duration(seconds: 12);
    if (within != null) {
      final left = within - watch.elapsed;
      if (left <= Duration.zero) break;
      if (left < wait) wait = left;
    }
    try {
      final r = await s.search(asked).timeout(wait);
      final tracks = [for (final x in r) if (x.kind == ResultKind.track && x.track?.isPlayable == true) x.track!];
      // The very recording, where its code is known; names otherwise.
      if (isrc != null) {
        // One recording is on several releases: the wanted album's cover
        // and name first, a compilation's only when that isn't here.
        final coded = tracks.where((t) => Isrcs.same(isrc, t.id, duration, t.duration)).toList();
        var exact = coded.where((t) => album != null && _recordingName(t.album) == _recordingName(album)).firstOrNull ?? coded.firstOrNull;
        if (exact == null && s is IsrcLookup) {
          try {
            // What the search left of the time allowed, not the whole again.
            var left = within == null ? wait : within - watch.elapsed;
            if (left > wait) left = wait;
            if (left > Duration.zero) exact = await (s as IsrcLookup).byIsrc(isrc, asked, duration).timeout(left);
          } catch (_) {
            // Its names may still do.
          }
        }
        if (exact != null) return exact;
      }
      final best = bestMatch(q, tracks, duration: duration);
      if (best != null && matchScore(q, best, duration: duration) >= confident) return best;
      seen.addAll(tracks);
    } catch (_) {
      // That source is down or slow; try the next one.
    }
  }
  return bestMatch(q, seen, duration: duration);
}

/// The best match for [onAir] among [candidates], or null when none is
/// close enough. Earlier candidates win ties.
///
/// [duration] only changes the ranking: when every candidate has the wrong
/// length (the song only exists as a music video with an intro, say), the
/// best match by title and artist still wins.
Track? bestMatch(String onAir, List<Track> candidates, {Duration? duration}) {
  Track? best;
  var bestScore = 0.0;
  for (final t in candidates) {
    final s = matchScore(onAir, t, duration: duration);
    if (s > bestScore) {
      best = t;
      bestScore = s;
    }
  }
  if (bestScore >= 0.7) return best;
  return duration == null ? null : bestMatch(onAir, candidates);
}

/// " - 2009 Remaster" and the like at the end, as Spotify writes them: the
/// same song, so it doesn't count against a match.
final _remastered = RegExp(r'\s+[-–—]\s+(?:\d{4}\s+)?(?:digital(?:ly)?\s+)?remaster(?:ed)?(?:\s+(?:\d{4}|version))?\s*$', caseSensitive: false);

const _versionWords = ['remix', 'live', 'cover', 'karaoke', 'instrumental', 'acoustic', 'sped up', 'slowed', 'nightcore', 'mix'];
final _versionPatterns = [for (final w in _versionWords) RegExp('\\b$w\\b')];

/// 0 (unrelated) … 1 (same title and artist). With [duration] (the length
/// the song should have), a result within a few seconds gets a small bonus,
/// one that is clearly longer or shorter loses points.
double matchScore(String onAir, Track t, {Duration? duration}) {
  final asked = onAir.replaceFirst(_remastered, '');
  double as(String title, String artist) => _scoreAs(asked, t, title.replaceFirst(_remastered, ''), artist, duration);
  final score = as(t.rawTitle, t.rawArtist);
  // Guests in the title are as good as guests among the artists.
  final everyone = [
    for (final part in creditParts(t.rawArtist)) if (part.isName) part.text,
    ...featuredIn(t.rawTitle, t.rawArtist).guests,
    ...producersIn(t.rawTitle, t.rawArtist).guests,
  ];
  if (everyone.length < 2) return score;
  final credited = as(t.rawTitle, everyone.join(', '));
  return credited > score ? credited : score;
}

double _scoreAs(String onAir, Track t, String name, String by, Duration? duration) {
  final title = _words(name);
  final artist = _words(by);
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
  final full = '$name ${t.album}'.toLowerCase();
  for (final w in _versionPatterns) {
    if (w.hasMatch(full) && !w.hasMatch(asked)) {
      score -= 0.3;
      break;
    }
  }
  return score + lengthAdjustment(duration, t.duration);
}

/// Whether [found] is plainly the song [wanted]: the same title, word for word,
/// by the same artist. A score also lets "Atlas Ensemble" pass for "Atlas" and
/// "Home Coming" for "Coming Home", which is fine for a list you look through,
/// not for a file or a stream put in the song's place unasked.
bool sameNames(Track wanted, Track found) {
  String plain(String s) => _wordList(s).join(' ');
  Set<String> credited(String artist) {
    final name = artist.replaceFirst(RegExp(r'(\s*-\s*topic|\s*vevo|\s+official)$', caseSensitive: false), '');
    return {
      for (final one in [name, Track.primaryArtist(name), ...name.split(RegExp(r'\s*(?:[,;&/]|\s(?:x|and|feat\.?|ft\.?)\s)\s*', caseSensitive: false))])
        if (plain(one).isNotEmpty) plain(one),
    };
  }

  final title = plain(wanted.rawTitle);
  if (title.isEmpty) return false;
  final artists = {plain(wanted.rawArtist), plain(Track.primaryArtist(wanted.rawArtist))}..remove('');
  final parts = found.rawTitle.split(RegExp(r'\s+[-–—|]\s+'));
  return [
    (found.rawTitle, found.rawArtist),
    // "Artist - Title", as uploads are often named.
    if (parts.length >= 2) (parts.sublist(1).join(' '), parts.first),
    if (parts.length >= 2) (parts.first, parts.sublist(1).join(' ')),
  ].any((as) =>
      plain(as.$1) == title &&
      credited(as.$2).any(artists.contains) &&
      // "(feat. Bo)" isn't "(feat. Cy)", however either is written.
      sameGuests(wanted.rawTitle, wanted.rawArtist, as.$1, as.$2) != false);
}

/// How much the length difference changes a match score: 0 when either
/// length is unknown.
double lengthAdjustment(Duration? wanted, Duration? found) {
  if (wanted == null || found == null || wanted <= Duration.zero || found <= Duration.zero) return 0;
  final diff = (wanted - found).inMilliseconds.abs() / 1000;
  if (diff <= 3) return 0.05;
  if (diff <= 10) return 0;
  if (diff <= 30) return -0.15;
  return -0.35;
}

/// Lowercase words, without brackets like "(2009 Remaster)" or "[Explicit]".
Set<String> _words(String s) => _wordList(s).toSet();

/// A bracket that only says how the song was released.
final _noise = RegExp(r'[\(\[][^\)\]]*(remaster|explicit|official|audio|video|lyrics|version|radio edit|soundtrack|original mix|from )[^\)\]]*[\)\]]');

/// Words that make it another recording, so their bracket stays.
final _otherTake = RegExp(r'\b(live|acoustic|instrumental|remix|demo|karaoke|unplugged|acapella|a cappella)\b');
final _releaseWords = RegExp(r'\b(official|audio|video|lyrics|version)\b');

List<String> _wordList(String s) => bareTitle(s)
    .toLowerCase()
    .replaceAllMapped(_noise, (m) => _otherTake.hasMatch(m[0]!) ? m[0]!.replaceAll(_releaseWords, ' ') : ' ')
    // Guests: their bracket, or what follows up to the next bracket or dash.
    .replaceAll(RegExp(r'[\(\[]\s*(feat|ft)\b\.?[^\)\]]*[\)\]]'), ' ')
    .replaceAll(RegExp(r'\b(feat|ft)\b\.?(?:(?!\s[-–—|]\s)[^\(\[\)\]])*'), ' ')
    .replaceAll('&', ' ')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .split(' ')
    .where((w) => w.isNotEmpty && w != 'the' && w != 'and' && w != 'x')
    .toList();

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

/// Search results with a song you have as your own file swapped for that file.
/// [lookup] is over those files; a result without a length, or one to [keep]
/// (you liked that very copy), is left as it is.
List<Track> preferOwnFiles(List<Track> results, LibrarySongLookup lookup,
    {bool Function(Track)? keep, void Function(Track own, Track online)? onMatch}) {
  final seen = <String>{};
  Track mine(Track t) {
    final own = t.isLocal || t.duration == null || (keep?.call(t) ?? false) ? null : lookup.ofTrack(t);
    if (own != null) onMatch?.call(own, t);
    return own ?? t;
  }

  return [
    for (final t in results)
      if (mine(t) case final song when seen.add(song.id)) song,
  ];
}
