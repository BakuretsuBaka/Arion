/// Genre names as the services and file tags write them, made into one
/// spelling each, so "Rap/Hip Hop" (Deezer), "Hip-Hop/Rap" (Apple) and
/// "hip hop" (a file) are one genre.
library;

/// Nothing but letters and digits, lowercase: what spellings are compared by.
String _flat(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

/// Spellings (flattened) that stand for one genre.
const _same = <String, String>{
  'hiphop': 'Hip-Hop/Rap',
  'hiphoprap': 'Hip-Hop/Rap',
  'raphiphop': 'Hip-Hop/Rap',
  'rap': 'Hip-Hop/Rap',
  'rnb': 'R&B',
  'rb': 'R&B',
  'rnbsoul': 'R&B',
  'rbsoul': 'R&B',
  'electro': 'Electronic',
  'electronic': 'Electronic',
  'electronica': 'Electronic',
  'edm': 'Electronic',
  'electronicdance': 'Electronic',
  'pop': 'Pop',
  'popmusic': 'Pop',
  'rock': 'Rock',
  'alternative': 'Alternative',
  'alt': 'Alternative',
  'kpop': 'K-Pop',
  'jpop': 'J-Pop',
  'filmsgames': 'Soundtrack',
  'soundtrack': 'Soundtrack',
  'soundtracks': 'Soundtrack',
  'score': 'Soundtrack',
  'ost': 'Soundtrack',
  'latin': 'Latin',
  'latino': 'Latin',
  'musicalatina': 'Latin',
  'world': 'World',
  'worldmusic': 'World',
  'classical': 'Classical',
  'classic': 'Classical',
  'kids': 'Kids',
  'childrens': 'Kids',
  'childrensmusic': 'Kids',
};

/// Too vague to say anything about a song.
const _vague = {
  'other', 'others', 'music', 'unknown', 'misc', 'miscellaneous', 'undefined', 'none', 'various', 'genre', 'na', 'untitled',
  'podcast', 'podcasts', 'speech', 'audiobook', 'audiobooks', 'spokenword', 'radio', 'radioprogram', 'mp3', 'default', 'unspecified',
};

/// One genre name as shown, or null when it says nothing ("Other", an old
/// ID3 number such as "(13)", a stray word of tag spam).
String? cleanGenre(String? raw) {
  if (raw == null) return null;
  final text = raw.replaceAll('\u0000', ' ').trim();
  if (text.isEmpty || text.length > 40) return null;
  final flat = _flat(text);
  // ID3v1 stores a number: "(13)" or "13".
  if (flat.isEmpty || RegExp(r'^\d+$').hasMatch(flat) || _vague.contains(flat)) return null;
  final known = _same[flat];
  if (known != null) return known;
  final words = text.split(RegExp(r'\s+')).map((w) {
    if (w.isEmpty) return w;
    // Mixed case is a deliberate spelling ("DnB", "IDM"); the rest is tidied.
    final mixed = w != w.toLowerCase() && w != w.toUpperCase();
    final tidy = mixed || (w == w.toUpperCase() && w.length <= 3) ? w : w.toLowerCase();
    return tidy[0].toUpperCase() + tidy.substring(1);
  });
  return words.join(' ');
}

/// How many genres a song keeps. Showing fewer is a setting, so the rest are
/// kept here.
const storedGenres = 10;

/// The distinct genres in [raw], cleaned, in order. A tag can hold several in
/// one string ("Pop; Rock"); [max] keeps the first few.
List<String> cleanGenres(Iterable<String?> raw, {int max = storedGenres}) {
  final seen = <String>{};
  final out = <String>[];
  for (final value in raw) {
    for (final part in (value ?? '').split(RegExp(r'[;\u0000]'))) {
      final genre = cleanGenre(part);
      if (genre != null && seen.add(genre.toLowerCase())) out.add(genre);
      if (out.length >= max) return out;
    }
  }
  return out;
}
