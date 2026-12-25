import 'package:flutter/foundation.dart';
import '../core/track.dart';
import '../sources/soundcloud.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'song_match.dart';
import '../core/names.dart';

/// The songs for a "song radio" started from [seed]; the seed comes first.
/// Never throws: when nothing can be found the result is just the seed.
///
/// 1. A YouTube Music song uses YouTube Music's own radio.
/// 2. Any other song is first found on YouTube Music (title and artist have
///    to match), then its radio is used.
/// 3. Not found there: SoundCloud's station, for the artist when this is an
///    [artist]'s radio, else for the song.
/// 4. Nothing there either: songs by the same artist from your sources.
Future<List<Track>> buildSongRadio(Track seed, List<OnlineSource> sources, {String? artist}) async {
  final yt = sources.whereType<YouTubeMusicSource>().firstOrNull;
  try {
    if (yt != null) {
      var videoId = seed.id.startsWith('yt:') ? seed.id.substring(3) : null;
      if (videoId == null && seed.artist != 'Unknown artist') {
        final q = '${seed.rawArtist} ${seed.rawTitle}';
        final found = await yt.search(q).timeout(const Duration(seconds: 12));
        final match = bestMatch('${seed.rawArtist} - ${seed.rawTitle}',
            [for (final r in found) if (r.track != null) r.track!]);
        if (match != null) videoId = match.id.substring(3);
      }
      if (videoId != null) {
        final songs = await yt.radio(videoId).timeout(const Duration(seconds: 15));
        final rest = _without(songs, seed);
        if (rest.length >= 3) return [seed, ...rest];
      }
    }
  } catch (e) {
    debugPrint('Could not build song radio: $e');
  }
  final sc = sources.whereType<SoundCloudSource>().firstOrNull;
  if (sc != null) {
    for (final station in [
      if (artist != null) () => sc.artistStation(artist),
      () => sc.songStation(seed),
    ]) {
      try {
        final rest = _without(await station().timeout(const Duration(seconds: 15)), seed);
        if (rest.length >= 3) return [seed, ...rest];
      } catch (e) {
        debugPrint('Could not read a SoundCloud station: $e');
      }
    }
  }
  // Neither has it (or they're unreachable): same artist elsewhere.
  if (seed.artist != 'Unknown artist') {
    final lists = await Future.wait([
      for (final s in sources)
        s
            .search(seed.artist)
            .timeout(const Duration(seconds: 12))
            .then((r) => [
                  for (final x in r)
                    if (x.kind == ResultKind.track &&
                        x.track?.isPlayable == true &&
                        sameArtist(x.track!.artist, seed.artist))
                      x.track!
                ])
            .catchError((Object _) => <Track>[]),
    ]);
    final rest = _without([for (final l in lists) ...l], seed)..shuffle();
    if (rest.isNotEmpty) return [seed, ...rest];
  }
  return [seed];
}


List<Track> _without(List<Track> songs, Track seed) {
  // The same song is the same title by the same artist, wherever it is from.
  // Another artist's song of that name is another song.
  String key(Track t) => '${t.rawTitle.trim().toLowerCase()}|${Track.primaryArtist(t.rawArtist).trim().toLowerCase()}';
  final seen = <String>{seed.id}, heard = <String>{key(seed)};
  return [
    for (final s in songs)
      if (seen.add(s.id) && heard.add(key(s))) s,
  ];
}
