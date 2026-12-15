import 'track.dart';

/// Other things people type for a source.
const _aliases = {
  'yt': TrackOrigin.youtube,
  'ytm': TrackOrigin.youtube,
  'sc': TrackOrigin.soundcloud,
  'jiosaavn': TrackOrigin.saavn,
};

String _flat(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// What a search box inside your music understands: words that must all be in
/// the title, artist or album, "source:musify" to keep only songs from a
/// source, and "genre:pop" for a genre ("genre:hiphop" finds Hip-Hop/Rap).
/// Several source: words keep songs from any of them, and so do several genre:
/// words. [genresOf] says the genres of a song; its own by default.
bool Function(Track) trackMatcher(String query, {List<String> Function(Track)? genresOf}) {
  final words = <String>[];
  final sources = <String>[];
  final genres = <String>[];
  for (final word in query.toLowerCase().trim().split(RegExp(r'\s+'))) {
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
