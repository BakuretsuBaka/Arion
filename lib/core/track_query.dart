import 'track.dart';

/// Other things people type for a source.
const _aliases = {
  'yt': TrackOrigin.youtube,
  'ytm': TrackOrigin.youtube,
  'sc': TrackOrigin.soundcloud,
  'jiosaavn': TrackOrigin.saavn,
};

/// What a search box inside your music understands: words that must all be in
/// the title, artist or album, and "source:musify" to keep only songs from a
/// source. Several source: words keep songs from any of them.
bool Function(Track) trackMatcher(String query) {
  final words = <String>[];
  final sources = <String>[];
  for (final word in query.toLowerCase().trim().split(RegExp(r'\s+'))) {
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
  return (t) {
    if (sources.isNotEmpty && !origins.contains(t.origin)) return false;
    if (words.isEmpty) return true;
    final text = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
    return words.every(text.contains);
  };
}
