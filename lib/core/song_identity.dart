import 'featured.dart';
import 'track.dart';

/// Which stored songs are the same recording from different sources, for
/// counting plays together. Nothing is stored or renamed: a song keeps its id
/// everywhere, and only what is counted looks at this.
///
/// Wrongly joining two songs is worse than keeping one apart, so it is strict:
/// the main artist and the title have to match (a version in the title, like
/// "(Live)" or "(Remix)", counts), and so does the length, which also has to
/// be known for both.
class SongIdentity {
  /// Copies of one song can differ a little in length from source to source.
  static const maxLengthGap = Duration(seconds: 3);

  /// What copies of one recording share, or null for a song that can't be
  /// told apart safely (radio, podcasts, no known artist or length).
  /// Remembered for each song: the whole history is looked through at once.
  static String? keyOf(Track t) {
    final names = Track.namesKnown;
    if (_keys[t] case (final known, final key) when known == names) return key;
    final key = _keyOf(t);
    _keys[t] = (names, key);
    return key;
  }

  static final _keys = Expando<(int, String?)>();

  static String? _keyOf(Track t) {
    // A remix is meant to be its own song.
    if (t.isRadio || t.isPodcast || t.remix != null) return null;
    final length = t.duration;
    if (length == null || length < const Duration(seconds: 1)) return null;
    final artist = _words(Track.primaryArtist(t.rawArtist));
    final title = _title(t.rawTitle);
    if (artist.isEmpty || artist == 'unknown artist' || title.isEmpty) return null;
    return '$artist|$title';
  }

  /// A title as words only; who is featured, and labels like "(Official
  /// Audio)", are left out, but a version ("Live", "Remix", "Remastered") stays.
  static String _title(String title) {
    var s = bareTitle(title).toLowerCase();
    s = s.replaceAllMapped(_brackets, (m) => _noise.hasMatch(m[1]!) ? ' ' : ' ${m[1]} ');
    s = s.replaceFirst(_featured, ' ');
    return _words(s);
  }

  static final _brackets = RegExp(r'[\(\[]([^\)\]]*)[\)\]]');
  static final _noise = RegExp(
    r'^\s*(feat\b|ft\b|featuring\b|with\b|explicit\b|clean\b|official\b|audio\b|lyrics?\b|lyric video\b|video\b|visuali[sz]er\b|hd\b|hq\b)',
  );
  static final _featured = RegExp(r' (feat\.?|ft\.?|featuring) .*$');

  static String _words(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  /// For every id that has other copies of the same song: the id of the copy
  /// they are counted as, the one played most ([plays], then the lower id).
  /// Ids without a twin are not in the result.
  static Map<String, String> merge(Iterable<Track> tracks, Map<String, int> plays) {
    final byKey = <String, List<Track>>{};
    for (final t in tracks) {
      final key = keyOf(t);
      if (key != null) (byKey[key] ??= []).add(t);
    }
    final out = <String, String>{};
    for (final group in byKey.values) {
      if (group.length < 2) continue;
      group.sort((a, b) => a.duration!.compareTo(b.duration!));
      var cluster = <Track>[];
      void close() {
        if (cluster.length > 1) {
          var best = cluster.first;
          for (final t in cluster.skip(1)) {
            final more = (plays[t.id] ?? 0) - (plays[best.id] ?? 0);
            if (more > 0 || (more == 0 && t.id.compareTo(best.id) < 0)) best = t;
          }
          for (final t in cluster) {
            if (t.id != best.id) out[t.id] = best.id;
          }
        }
        cluster = [];
      }

      for (final t in group) {
        if (cluster.isNotEmpty && t.duration! - cluster.first.duration! > maxLengthGap) close();
        cluster.add(t);
      }
      close();
    }
    return out;
  }
}
