import 'package:flutter/foundation.dart';
import '../core/featured.dart';
import '../core/track.dart';
import '../sources/soundcloud.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'game_radio.dart';
import 'song_match.dart';
import '../core/names.dart';

/// The songs for a "song radio" started from [seed]; the seed comes first.
/// Never throws: when nothing can be found the result is just the seed.
///
/// 1. A YouTube Music song uses YouTube Music's own radio.
/// 2. A SoundCloud song uses SoundCloud's station: the artist's when this is
///    an [artist]'s radio, else the song's. So does the radio of a SoundCloud
///    artist page, which hands over its account's [station].
/// 3. Any other song is first found on YouTube Music (title and artist have
///    to match), then its radio is used; failing that, SoundCloud's station.
///    For a SoundCloud song YouTube Music is the fallback this way round.
/// 4. Nothing there either: songs by the same artist from your sources.
///
/// A game rip (Zophar, KHInsider) is different: see [gameRadio].
Future<List<Track>> buildSongRadio(Track seed, List<OnlineSource> sources,
    {String? artist, Future<List<Track>> Function()? station}) async {
  final yt = sources.whereType<YouTubeMusicSource>().firstOrNull;
  final sc = sources.whereType<SoundCloudSource>().firstOrNull;
  List<Track>? radio(List<Track> songs) {
    final rest = _without(songs, seed);
    return rest.length >= 3 ? [seed, ...rest] : null;
  }

  Future<List<Track>?> youtube() async {
    if (yt == null) return null;
    try {
      var videoId = seed.id.startsWith('yt:') ? seed.id.substring(3) : null;
      if (videoId == null && seed.artist != 'Unknown artist') {
        final q = '${seed.rawArtist} ${bareTitle(seed.rawTitle)}';
        final found = await yt.search(q).timeout(const Duration(seconds: 12));
        final match = bestMatch('${seed.rawArtist} - ${seed.rawTitle}',
            [for (final r in found) if (r.track != null) r.track!]);
        if (match != null) videoId = match.id.substring(3);
      }
      if (videoId != null) return radio(await yt.radio(videoId).timeout(const Duration(seconds: 15)));
    } catch (e) {
      debugPrint('Could not build song radio: $e');
    }
    return null;
  }

  Future<List<Track>?> soundcloud() async {
    if (sc == null) return null;
    for (final ask in [
      ?station ?? (artist == null ? null : () => sc.artistStation(artist)),
      () => sc.songStation(seed),
    ]) {
      try {
        if (radio(await ask().timeout(const Duration(seconds: 15))) case final songs?) return songs;
      } catch (e) {
        debugPrint('Could not read a SoundCloud station: $e');
      }
    }
    return null;
  }

  // Game rips can't be matched elsewhere: their own site has what goes with them.
  if (await gameRadio(seed, sources) case final songs?) return songs;

  for (final ask in station != null || seed.id.startsWith('sc:') ? [soundcloud, youtube] : [youtube, soundcloud]) {
    if (await ask() case final songs?) return songs;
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
  String key(Track t) => '${bareTitle(t.rawTitle).trim().toLowerCase()}|${Track.primaryArtist(t.rawArtist).trim().toLowerCase()}';
  final seen = <String>{seed.id}, heard = <String>{key(seed)};
  return [
    for (final s in songs)
      if (seen.add(s.id) && heard.add(key(s))) s,
  ];
}
