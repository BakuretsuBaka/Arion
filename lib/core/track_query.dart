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
final _tokens = RegExp(r'(?:artist|album):"[^"]*"?|\S+', caseSensitive: false);

String _spaced(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

/// Whether [field] has [wanted] at the start of a word; a number only as a
/// whole one, so album:17 isn't every album of 2017 or 170.
bool _has(String field, String wanted) =>
    ' ${_spaced(field)} '.contains(RegExp(r'^\d+$').hasMatch(wanted) ? ' $wanted ' : ' $wanted');

/// The "artist:" and "album:" of a search. [plain] is what to ask a source
/// for: everything typed, without those two labels.
class FieldQuery {
  factory FieldQuery(String query) {
    final plain = <String>[], artists = <String>[], albums = <String>[];
    for (final match in _tokens.allMatches(query.trim())) {
      final token = match[0]!;
      final label = RegExp(r'^(artist|album):', caseSensitive: false).firstMatch(token);
      if (label == null) {
        plain.add(token);
        continue;
      }
      final value = token.substring(label.end).replaceAll('"', '').trim();
      // Nothing after the colon yet: still typing.
      if (_spaced(value).isEmpty) continue;
      plain.add(value);
      (label[1]!.toLowerCase() == 'artist' ? artists : albums).add(_spaced(value));
    }
    return FieldQuery._(plain.join(' '), artists, albums);
  }
  const FieldQuery._(this.plain, this.artists, this.albums);

  final String plain;
  final List<String> artists, albums;
  bool get isEmpty => artists.isEmpty && albums.isEmpty;

  bool artist(String credit) => artists.isEmpty || artists.any((w) => _has(credit, w));
  bool album(String name) => albums.isEmpty || albums.any((w) => _has(name, w));
  bool track(Track t) => artist(t.credit) && album(t.album);
}

/// What a search box inside your music understands: words that must all be in
/// the title, artist or album, "source:musify" to keep only songs from a
/// source, and "genre:pop" for a genre ("genre:hiphop" finds Hip-Hop/Rap).
/// "artist:x" and "album:y" look in that field only. Several of one kind keep
/// songs matching any of them. [genresOf] says the genres of a song; its own by default.
bool Function(Track) trackMatcher(String query, {List<String> Function(Track)? genresOf}) {
  final words = <String>[];
  final sources = <String>[];
  final genres = <String>[];
  final fields = FieldQuery(query);
  for (final word in [for (final m in _tokens.allMatches(query.toLowerCase().trim())) m[0]!]) {
    if (word.startsWith('artist:') || word.startsWith('album:')) continue;
    if (word.startsWith('source:')) {
      // Nothing after the colon yet: still typing.
      if (word.length > 7) sources.add(word.substring(7));
    } else if (word.startsWith('genre:')) {
      final genre = _flat(word.substring(6));
      if (genre.isNotEmpty) genres.add(genre);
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
  return (t) {
    if (!fields.track(t)) return false;
    if (sources.isNotEmpty && !origins.contains(t.origin)) return false;
    if (genres.isNotEmpty) {
      final own = [for (final g in genresOf?.call(t) ?? t.genres) _flat(g)];
      if (!genres.any((wanted) => own.any((g) => g.contains(wanted)))) return false;
    }
    if (words.isEmpty) return true;
    final text = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
    return words.every(text.contains);
  };
}
