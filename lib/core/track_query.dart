import 'game_soundtrack.dart';
import '../services/lyrics.dart' show searchableWords;
import 'track.dart';

/// Other things people type for a source.
const _aliases = {
  'yt': TrackOrigin.youtube,
  'ytm': TrackOrigin.youtube,
  'sc': TrackOrigin.soundcloud,
  'jiosaavn': TrackOrigin.saavn,
};

String _flat(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// One word of a search, or artist:"two words" kept together.
final _tokens = RegExp(r'(?:artist|album|title|console|genre|lyrics):"[^"]*"?|\S+', caseSensitive: false);

final _label = RegExp(r'^(artist|album|title|year|length|explicit|format|console|genre|lyrics):', caseSensitive: false);

String _spaced(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

/// Whether [field] has [wanted] at the start of a word; a number only as a
/// whole one, so album:17 isn't every album of 2017 or 170.
bool _has(String field, String wanted) =>
    ' ${_spaced(field)} '.contains(RegExp(r'^\d+$').hasMatch(wanted) ? ' $wanted ' : ' $wanted');

/// "x", "x-y", ">x" or "<x" as the lowest and highest that count, where [read]
/// understands the numbers. Null while it isn't one yet.
(int, int)? _range(String text, int? Function(String) read) {
  const most = 1 << 40;
  if (text.startsWith('>') || text.startsWith('<')) {
    final n = read(text.substring(1));
    if (n == null) return null;
    return text.startsWith('>') ? (n + 1, most) : (0, n - 1);
  }
  final parts = text.split('-');
  final from = read(parts.first), to = read(parts.last);
  return parts.length > 2 || from == null || to == null ? null : (from, to);
}

int? _year(String text) => RegExp(r'^\d{4}$').hasMatch(text) ? int.parse(text) : null;

/// "5" minutes, or "4:30", in seconds.
int? _seconds(String text) {
  final m = RegExp(r'^(\d{1,3})(?::([0-5]\d))?$').firstMatch(text);
  return m == null ? null : int.parse(m[1]!) * 60 + int.parse(m[2] ?? '0');
}

/// The labelled words of a search, such as "artist:x" or "year:2010-2019".
/// [plain] is what to ask a source for: everything typed without labels, and
/// without the words no source understands.
class FieldQuery {
  factory FieldQuery(String query) {
    final plain = <String>[], artists = <String>[], albums = <String>[], titles = <String>[], formats = <String>[];
    final years = <(int, int)>[], lengths = <(int, int)>[];
    final explicit = <bool>{};
    final consoles = <String>[], genres = <String>[], lyrics = <String>[];
    for (final match in _tokens.allMatches(query.trim())) {
      final token = match[0]!;
      final label = _label.firstMatch(token);
      if (label == null) {
        plain.add(token);
        continue;
      }
      // Nothing usable after the colon yet means still typing.
      final value = token.substring(label.end).replaceAll('"', '').trim();
      switch (label[1]!.toLowerCase()) {
        case final kind && ('artist' || 'album' || 'title'):
          if (_spaced(value).isEmpty) continue;
          plain.add(value);
          (kind == 'artist' ? artists : kind == 'album' ? albums : titles).add(_spaced(value));
        case 'lyrics':
          // Only your songs have lyrics here: no source is asked for them.
          if (searchableWords(value).trim().isNotEmpty) lyrics.add(searchableWords(value));
        case 'console':
          if (_spaced(value).isNotEmpty) consoles.add(_spaced(value));
        case 'genre':
          if (_flat(value).isNotEmpty) genres.add(_flat(value));
        case 'year':
          if (_range(value, _year) case final range?) years.add(range);
        case 'length':
          if (_range(value, _seconds) case final range?) lengths.add(range);
        case 'explicit':
          final v = value.toLowerCase();
          if (v == 'yes' || v == 'no') explicit.add(v == 'yes');
        case 'format':
          final v = value.toLowerCase().replaceAll('.', '');
          if (v.isNotEmpty) formats.add(v);
      }
    }
    return FieldQuery._(plain.join(' '), artists, albums, titles, years, lengths, explicit, formats, consoles, genres, lyrics);
  }
  const FieldQuery._(this.plain, this.artists, this.albums, this.titles, this.years, this.lengths, this.explicit, this.formats, this.consoles, this.genres, this.lyrics);

  /// The file [Track] is kept in, a download included: set at startup, since
  /// a downloaded song doesn't carry its file itself.
  static String? Function(Track)? fileOf;

  /// Whether a song's lyrics have [words]: set at startup, like [fileOf].
  /// [asked]: by "lyrics:", also with the setting for other searches off.
  static bool Function(Track, String words, {bool asked})? sung;

  final String plain;

  /// Flattened: "hip hop" and "Hip-Hop" are one.
  final List<String> artists, albums, titles, formats, consoles, genres;

  /// As [searchableWords] has them.
  final List<String> lyrics;
  final List<(int, int)> years, lengths;
  final Set<bool> explicit;

  /// Words only a song can answer, not an album or artist by its name.
  bool get songOnly => titles.isNotEmpty || years.isNotEmpty || lengths.isNotEmpty || explicit.isNotEmpty || formats.isNotEmpty || genres.isNotEmpty || lyrics.isNotEmpty;
  bool get isEmpty => artists.isEmpty && albums.isEmpty && consoles.isEmpty && !songOnly;

  /// Whether the console [name] is one asked for, however either is written:
  /// "console:ps" is every PlayStation, "console:playstation" the first.
  bool console(String? name) {
    if (consoles.isEmpty) return true;
    if (name == null || name.isEmpty) return false;
    // A soundtrack can name several.
    return name.split(',').any((one) {
      final own = gamePlatform(one) ?? soundtrackName(one);
      return consoles.any((w) => switch (gamePlatform(w)) {
            final known? => own == known,
            null => _has(own, w),
          });
    });
  }

  bool artist(String credit) => artists.isEmpty || artists.any((w) => _has(credit, w));
  bool album(String name) => albums.isEmpty || albums.any((w) => _has(name, w));

  bool track(Track t, {int? Function(Track)? yearOf, List<String> Function(Track)? genresOf}) {
    if (!artist(t.credit) || !album(t.album) || !console(t.consoles ?? t.gameRipPlatform)) return false;
    if (titles.isNotEmpty && !titles.any((w) => _has(t.title, w))) return false;
    // Each is asked, so all of them get read.
    if (lyrics.isNotEmpty && ![for (final w in lyrics) sung?.call(t, w, asked: true) ?? false].contains(true)) return false;
    if (genres.isNotEmpty) {
      final own = [for (final g in genresOf?.call(t) ?? t.genres) _flat(g)];
      if (!genres.any((wanted) => own.any((g) => g.contains(wanted)))) return false;
    }
    if (years.isNotEmpty) {
      final year = yearOf == null ? t.year : yearOf(t);
      if (year == null || !years.any((r) => year >= r.$1 && year <= r.$2)) return false;
    }
    if (lengths.isNotEmpty) {
      final seconds = t.duration?.inSeconds;
      if (seconds == null || !lengths.any((r) => seconds >= r.$1 && seconds <= r.$2)) return false;
    }
    if (explicit.isNotEmpty && !explicit.contains(t.explicit)) return false;
    if (formats.isNotEmpty) {
      // Where the files are known, one that is gone has no format.
      final file = (fileOf == null ? t.path ?? t.openedFile : fileOf!(t))?.toLowerCase();
      if (file == null || !formats.any((f) => file.endsWith('.$f'))) return false;
    }
    return true;
  }
}

/// What a search box inside your music understands: words that must all be in
/// the title, artist or album, "source:musify" to keep only songs from a
/// source, and "genre:pop" for a genre ("genre:hiphop" finds Hip-Hop/Rap).
/// "artist:", "album:" and "title:" look in that field only, "lyrics:" in the
/// words sung, and "year:",
/// "length:", "explicit:", "format:" and "console:" filter by those, see
/// [FieldQuery].
/// Several of one kind keep songs matching any of them. [genresOf] says the genres of a song; its own by default.
bool Function(Track) trackMatcher(String query, {List<String> Function(Track)? genresOf, int? Function(Track)? yearOf}) {
  final words = <String>[];
  final sources = <String>[];
  final fields = FieldQuery(query);
  for (final word in [for (final m in _tokens.allMatches(query.toLowerCase().trim())) m[0]!]) {
    if (_label.hasMatch(word)) continue;
    if (word.startsWith('source:')) {
      // Nothing after the colon yet: still typing.
      if (word.length > 7) sources.add(word.substring(7));
    } else if (word.isNotEmpty) {
      words.add(word);
    }
  }
  final origins = {
    for (final source in sources)
      for (final origin in TrackOrigin.values)
        if (_aliases[source] == origin ||
            origin.name.startsWith(source) ||
            origin.label.toLowerCase().replaceAll(' ', '').startsWith(source))
          origin,
  };
  // In the lyrics the words count only as written, one after the other:
  // anywhere in a song, most words are.
  final phrase = searchableWords(words.join(' '));
  return (t) {
    if (!fields.track(t, yearOf: yearOf, genresOf: genresOf)) return false;
    if (sources.isNotEmpty && !origins.contains(t.origin)) return false;
    if (words.isEmpty) return true;
    final text = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
    return words.every(text.contains) || (FieldQuery.sung?.call(t, phrase) ?? false);
  };
}
