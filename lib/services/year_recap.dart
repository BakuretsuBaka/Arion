import '../core/track.dart';

/// A song, artist or album and how often it was played.
typedef Counted = ({Track track, String name, int plays});

/// A genre and how many of the year's plays were of it.
typedef GenreCount = ({String name, int plays});

/// What you listened to in one calendar year, from the listening history.
class YearRecap {
  YearRecap._({
    required this.year,
    required this.plays,
    required this.listened,
    required this.estimated,
    required this.songs,
    required this.artists,
    required this.albums,
    required this.topSongs,
    required this.topArtists,
    required this.topAlbums,
    required this.topGenres,
    required this.artistSongs,
    required this.albumSongs,
    required this.genreSongs,
    required this.monthSongs,
    required this.genrePlays,
    required this.needGenres,
    required this.days,
    required this.longestStreak,
    required this.busiestDay,
    required this.busiestDayPlays,
    required this.busiestMonth,
  });

  /// The songs of the "Your Top Songs" playlist.
  static const playlistSize = 100;

  /// A recap needs this many songs to be worth making.
  static const minSongs = 10;

  final int year;
  final int plays;

  /// Total playing time: what was measured, and for older plays the length of
  /// the song ([estimated]).
  final Duration listened;
  final bool estimated;

  /// How many different songs, artists and albums.
  final int songs, artists, albums;

  /// Most played first, with ties going to the one played last.
  final List<Counted> topSongs, topArtists, topAlbums;

  /// Songs that belong to what a slide shows, the most played first: each of
  /// [topArtists]' own, then those of the top album, the top genre and the
  /// busiest month.
  final List<List<Track>> artistSongs;
  final List<Track> albumSongs, genreSongs, monthSongs;

  /// The genres played most, by the first genre of each song, the biggest
  /// first. Only songs whose genre is known count.
  final List<GenreCount> topGenres;

  /// How many of [plays] were of a song whose genre is known.
  final int genrePlays;

  /// The most played songs of the year whose genre is not known (yet).
  final List<Track> needGenres;

  /// Days with at least one play, and the most days in a row.
  final int days, longestStreak;
  final DateTime busiestDay;
  final int busiestDayPlays;

  /// 1 to 12.
  final int busiestMonth;

  bool get isWorthShowing => topSongs.length >= minSongs;

  /// The years [plays] cover, newest first.
  static List<int> yearsOf(Iterable<int> playTimes) {
    final years = {for (final at in playTimes) DateTime.fromMillisecondsSinceEpoch(at).year};
    return years.toList()..sort((a, b) => b.compareTo(a));
  }

  /// null when nothing was played that year.
  static YearRecap? of(
    int year,
    Iterable<(String, int)> plays,
    Map<String, Track> tracks, {
    Map<(String, int), int> heard = const {},
    List<String> Function(Track)? genreOf,
  }) {
    final inYear = <(String, int, DateTime)>[];
    for (final (id, at) in plays) {
      final time = DateTime.fromMillisecondsSinceEpoch(at);
      if (time.year == year && tracks.containsKey(id)) inYear.add((id, at, time));
    }
    if (inYear.isEmpty) return null;

    // Songs without a length count as an average one.
    final known = [for (final (id, _, _) in inYear) ?tracks[id]!.duration?.inSeconds];
    final average = known.isEmpty ? 210 : known.reduce((a, b) => a + b) ~/ known.length;
    var seconds = 0;
    var estimated = false;

    final bySong = <String, (int, int)>{};
    final byArtist = <String, (int, int, Track)>{};
    final byAlbum = <String, (int, int, Track)>{};
    final byGenre = <String, int>{};
    var genrePlays = 0;
    final byDay = <DateTime, int>{};
    final byMonth = List.filled(13, 0);
    for (final (id, at, time) in inYear) {
      final t = tracks[id]!;
      final ms = heard[(id, at)];
      if (ms != null && ms > 0) {
        seconds += ms ~/ 1000;
      } else {
        // Older plays: no measure, so the length of the song.
        estimated = true;
        seconds += t.duration?.inSeconds ?? average;
      }
      bySong[id] = ((bySong[id]?.$1 ?? 0) + 1, at);
      // A play counts for every genre the song has, and once among the plays
      // with a known genre.
      final genres = (genreOf?.call(t) ?? t.genres).toSet();
      for (final genre in genres) {
        byGenre[genre] = (byGenre[genre] ?? 0) + 1;
      }
      if (genres.isNotEmpty) genrePlays++;
      final artist = Track.primaryArtist(t.artist);
      final a = byArtist[artist.toLowerCase()];
      byArtist[artist.toLowerCase()] = ((a?.$1 ?? 0) + 1, at, a?.$3 ?? t);
      if (t.album != 'Unknown album') {
        final b = byAlbum[t.albumKey];
        byAlbum[t.albumKey] = ((b?.$1 ?? 0) + 1, at, b?.$3 ?? t);
      }
      final day = DateTime(time.year, time.month, time.day);
      byDay[day] = (byDay[day] ?? 0) + 1;
      byMonth[time.month]++;
    }

    List<Counted> ranked<T>(Map<String, T> counts, int Function(T) plays, int Function(T) latest, Counted Function(String, T) make, int limit) {
      final keys = counts.keys.toList()
        ..sort((a, b) {
          final byPlays = plays(counts[b] as T).compareTo(plays(counts[a] as T));
          return byPlays != 0 ? byPlays : latest(counts[b] as T).compareTo(latest(counts[a] as T));
        });
      return [for (final k in keys.take(limit)) make(k, counts[k] as T)];
    }

    final genres = byGenre.entries.toList()
      ..sort((a, b) {
        final byPlays = b.value.compareTo(a.value);
        return byPlays != 0 ? byPlays : a.key.compareTo(b.key);
      });
    final unknown = [
      for (final e in bySong.entries)
        if ((genreOf?.call(tracks[e.key]!) ?? tracks[e.key]!.genres).isEmpty) e,
    ]..sort((a, b) => b.value.$1.compareTo(a.value.$1));

    final days = byDay.keys.toList()..sort();
    var streak = 1, longest = 1;
    for (var i = 1; i < days.length; i++) {
      // DateTime(y, m, d + 1) rolls over months and skips daylight-saving shifts.
      final next = DateTime(days[i - 1].year, days[i - 1].month, days[i - 1].day + 1);
      streak = days[i] == next ? streak + 1 : 1;
      if (streak > longest) longest = streak;
    }
    final busiest = byDay.entries.reduce((a, b) => b.value > a.value || (b.value == a.value && b.key.isAfter(a.key)) ? b : a);
    var month = 1;
    for (var m = 2; m <= 12; m++) {
      if (byMonth[m] > byMonth[month]) month = m;
    }

    final songIds = bySong.keys.toList()
      ..sort((a, b) {
        final byPlays = bySong[b]!.$1.compareTo(bySong[a]!.$1);
        return byPlays != 0 ? byPlays : bySong[b]!.$2.compareTo(bySong[a]!.$2);
      });
    List<Track> songsWhere(bool Function(Track) test) => [for (final id in songIds) if (test(tracks[id]!)) tracks[id]!].take(20).toList();
    final artists = ranked<(int, int, Track)>(byArtist, (v) => v.$1, (v) => v.$2, (k, v) => (track: v.$3, name: Track.primaryArtist(v.$3.artist), plays: v.$1), 5);
    final albums = ranked<(int, int, Track)>(byAlbum, (v) => v.$1, (v) => v.$2, (k, v) => (track: v.$3, name: v.$3.shownAlbum, plays: v.$1), 5);
    final inMonth = <String, int>{};
    for (final (id, _, time) in inYear) {
      if (time.month == month) inMonth[id] = (inMonth[id] ?? 0) + 1;
    }
    final monthSongs = inMonth.keys.toList()..sort((a, b) => inMonth[b]!.compareTo(inMonth[a]!));

    return YearRecap._(
      year: year,
      plays: inYear.length,
      listened: Duration(seconds: seconds),
      estimated: estimated,
      songs: bySong.length,
      artists: byArtist.length,
      albums: byAlbum.length,
      topSongs: ranked<(int, int)>(bySong, (v) => v.$1, (v) => v.$2, (id, v) => (track: tracks[id]!, name: tracks[id]!.title, plays: v.$1), playlistSize),
      topArtists: artists,
      topAlbums: albums,
      artistSongs: [for (final a in artists) songsWhere((t) => Track.primaryArtist(t.artist).toLowerCase() == a.name.toLowerCase())],
      albumSongs: albums.isEmpty ? const [] : songsWhere((t) => t.album != 'Unknown album' && t.albumKey == albums.first.track.albumKey),
      genreSongs: genres.isEmpty ? const [] : songsWhere((t) => (genreOf?.call(t) ?? t.genres).contains(genres.first.key)),
      monthSongs: [for (final id in monthSongs.take(20)) tracks[id]!],
      topGenres: [for (final e in genres.take(5)) (name: e.key, plays: e.value)],
      genrePlays: genrePlays,
      needGenres: [for (final e in unknown.take(300)) tracks[e.key]!],
      days: days.length,
      longestStreak: longest,
      busiestDay: busiest.key,
      busiestDayPlays: busiest.value,
      busiestMonth: month,
    );
  }
}
