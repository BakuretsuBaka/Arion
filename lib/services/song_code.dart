/// An Arion code: a song as a link to a small page on GitHub Pages (docs/s/
/// in the repo), shown as a QR code. Everything is in the part after "#",
/// which browsers don't send to the server. It names the song, so it works
/// whatever sources the other person has; the link of the source it came from
/// is only a shortcut.
class SongCode {
  const SongCode({required this.title, required this.artist, this.duration, this.link});

  final String title;
  final String artist;
  final Duration? duration;
  final String? link;

  static const prefix = 'https://bakuretsubaka.github.io/Arion/s/#';

  /// Longer codes are too fine to scan off a screen.
  static const _longest = 500;
  static const _longestName = 60;

  String encode() {
    String short(String s) => String.fromCharCodes(s.trim().runes.take(_longestName));
    String build(String? link) => '$prefix${Uri(queryParameters: {
          't': short(title),
          if (artist.trim().isNotEmpty) 'a': short(artist),
          if (duration case final d? when d > Duration.zero) 'd': '${d.inSeconds}',
          'u': ?link,
        }).query}';
    final whole = build(link);
    return whole.length <= _longest ? whole : build(null);
  }

  static final _code = RegExp(r'(?:arion:(?://)?song/|github\.io/Arion/s/?#)(\S+)', caseSensitive: false);

  /// The song in [text] (a link, or a message holding one), else null.
  static SongCode? decode(String text) {
    final m = _code.firstMatch(text);
    if (m == null) return null;
    try {
      final q = Uri.splitQueryString(m[1]!);
      final title = (q['t'] ?? '').trim(), artist = (q['a'] ?? '').trim();
      if (title.isEmpty || title.length > 300 || artist.length > 300) return null;
      final seconds = int.tryParse(q['d'] ?? '');
      // Anyone can write a code: only a web address is taken from it.
      final link = Uri.tryParse(q['u'] ?? '');
      return SongCode(
        title: title,
        artist: artist,
        duration: seconds != null && seconds > 0 && seconds < 24 * 3600 ? Duration(seconds: seconds) : null,
        link: link != null && const {'http', 'https'}.contains(link.scheme) && link.host.isNotEmpty ? link.toString() : null,
      );
    } catch (_) {
      return null;
    }
  }
}
