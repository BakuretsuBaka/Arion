import '../core/track.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'song_match.dart';

/// The songs for a "song radio" started from [seed]; the seed comes first.
/// Never throws: when nothing can be found the result is just the seed.
///
/// 1. A YouTube Music song uses YouTube Music's own radio.
/// 2. Any other song is first found on YouTube Music (title and artist have
///    to match), then its radio is used.
/// 3. Not found there: songs by the same artist from your sources.
Future<List<Track>> buildSongRadio(Track seed, List<OnlineSource> sources) async {
  final yt = sources.whereType<YouTubeMusicSource>().firstOrNull;
  try {
    if (yt != null) {
      var videoId = seed.id.startsWith('yt:') ? seed.id.substring(3) : null;
      if (videoId == null && seed.artist != 'Unknown artist') {
        final q = '${seed.artist} ${seed.title}';
        final found = await yt.search(q).timeout(const Duration(seconds: 12));
        final match = bestMatch('${seed.artist} - ${seed.title}',
            [for (final r in found) if (r.track != null) r.track!]);
        if (match != null) videoId = match.id.substring(3);
      }
      if (videoId != null) {
        final songs = await yt.radio(videoId).timeout(const Duration(seconds: 15));
        final rest = _without(songs, seed);
        if (rest.length >= 3) return [seed, ...rest];
      }
    }
  } catch (_) {}
  // The artist isn't on YouTube Music (or it's unreachable): same artist elsewhere.
  if (seed.artist != 'Unknown artist') {
    final lists = await Future.wait([
      for (final s in sources.where((s) => s.streamable))
        s
            .search(seed.artist)
            .timeout(const Duration(seconds: 12))
            .then((r) => [
                  for (final x in r)
                    if (x.kind == ResultKind.track &&
                        x.track?.isPlayable == true &&
                        _sameArtist(x.track!.artist, seed.artist))
                      x.track!
                ])
            .catchError((Object _) => <Track>[]),
    ]);
    final rest = _without([for (final l in lists) ...l], seed)..shuffle();
    if (rest.isNotEmpty) return [seed, ...rest];
  }
  return [seed];
}

bool _sameArtist(String a, String b) {
  String n(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
  final x = n(a), y = n(b);
  return x.isNotEmpty && y.isNotEmpty && (x == y || x.contains(y) || y.contains(x));
}

List<Track> _without(List<Track> songs, Track seed) {
  final seen = <String>{seed.id};
  final t = seed.title.toLowerCase();
  return [
    for (final s in songs)
      if (seen.add(s.id) && s.title.toLowerCase() != t) s,
  ];
}
