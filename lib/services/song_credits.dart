import 'dart:convert';

import '../core/featured.dart';
import '../core/track.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'song_match.dart';

typedef CreditSection = ({String role, List<String> names});

/// Who made a song. [title] and [artist] are of the song the credits belong
/// to, as the service names it, so a wrong match can be seen.
typedef SongCredits = ({List<CreditSection> sections, String service, String title, String artist});

/// Looks up who performed, wrote and produced a song: YouTube Music first,
/// JioSaavn for its own songs when YouTube Music has nothing. Only asked when
/// you open the credits.
class CreditsLookup {
  CreditsLookup({this.youtube, Future<String> Function(Uri)? get}) : _get = get ?? getText;

  /// Null when YouTube Music is turned off.
  final YouTubeMusicSource? youtube;
  final Future<String> Function(Uri) _get;

  /// Whether there is anywhere to ask about [t].
  static bool canAsk(Track t, {required bool youtube}) =>
      !t.isRadio && !t.isPodcast && t.rawArtist != 'Unknown artist' && t.rawTitle.trim().isNotEmpty && (youtube || _saavnId(t) != null);

  /// ListenFree is JioSaavn's catalogue under another name, with its ids.
  static String? _saavnId(Track t) => ['saavn:', 'listenfree:'].where(t.id.startsWith).map((p) => t.id.substring(p.length)).firstOrNull;

  /// Null when no service credits this song. Throws when none could be asked.
  Future<SongCredits?> of(Track t) async {
    Object? failure;
    // The song's own service first.
    for (final ask in t.id.startsWith('saavn:') ? [_fromSaavn, _fromYouTube] : [_fromYouTube, _fromSaavn]) {
      try {
        final found = await ask(t).timeout(const Duration(seconds: 25));
        if (found != null) return found;
      } catch (error) {
        failure = error;
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  Future<SongCredits?> _fromYouTube(Track t) async {
    final source = youtube;
    if (source == null) return null;
    var videoId = t.id.startsWith('yt:') ? t.id.substring(3) : null;
    var title = t.rawTitle, artist = t.rawArtist;
    if (videoId == null) {
      final match = sameSongIn(t, [
        for (final r in await source.search('${Track.primaryArtist(t.rawArtist)} ${bareTitle(t.rawTitle)}')) ?r.track,
      ]);
      if (match == null) return null;
      videoId = match.id.substring(3);
      title = match.rawTitle;
      artist = match.rawArtist;
    }
    final sections = await source.credits(videoId);
    return sections.isEmpty ? null : (sections: sections, service: source.name, title: title, artist: artist);
  }

  /// The candidate that is [song]: its title and artist, and about its length
  /// where both are known. Another song's credits are worse than none.
  static Track? sameSongIn(Track song, List<Track> candidates) {
    final name = '${Track.primaryArtist(song.rawArtist)} - ${song.rawTitle}';
    final length = song.duration;
    Track? best;
    var bestScore = 0.9;
    for (final c in candidates) {
      final other = c.duration;
      if (length != null && other != null && (length - other).abs() > const Duration(seconds: 7)) continue;
      final score = matchScore(name, c, duration: length);
      if (best == null ? score >= bestScore : score > bestScore) {
        best = c;
        bestScore = score;
      }
    }
    return best;
  }

  /// JioSaavn's own site names each artist's part; the mirrors Arion plays
  /// from leave that out.
  Future<SongCredits?> _fromSaavn(Track t) async {
    final id = _saavnId(t);
    if (id == null) return null;
    final body = jsonDecode(await _get(Uri.https('www.jiosaavn.com', '/api.php', {
      '__call': 'song.getDetails',
      'pids': id,
      '_format': 'json',
      '_marker': '0',
      'ctx': 'web6dot0',
      'api_version': '4',
    })));
    final sections = saavnSections(body);
    return sections.isEmpty ? null : (sections: sections, service: 'JioSaavn', title: t.rawTitle, artist: t.rawArtist);
  }

  /// The roles in JioSaavn's answer, under the names YouTube Music gives them.
  static List<CreditSection> saavnSections(Object? body) {
    final songs = body is Map ? body['songs'] : null;
    final info = songs is List && songs.isNotEmpty && songs.first is Map ? (songs.first as Map)['more_info'] : null;
    final map = info is Map ? info['artistMap'] : null;
    final artists = map is Map ? map['artists'] : null;
    const roles = {'singer': 'Performed by', 'music': 'Music', 'lyricist': 'Lyrics', 'starring': 'Starring'};
    final names = <String, List<String>>{};
    for (final a in artists is List ? artists : const []) {
      if (a is! Map) continue;
      final role = roles['${a['role']}'], name = '${a['name'] ?? ''}'.replaceAll('&amp;', '&').replaceAll('&#039;', "'").trim();
      if (role == null || name.isEmpty) continue;
      final list = names[role] ??= [];
      if (!list.contains(name)) list.add(name);
    }
    return [
      for (final role in roles.values)
        if (names[role] case final list?) (role: role, names: list),
    ];
  }
}
