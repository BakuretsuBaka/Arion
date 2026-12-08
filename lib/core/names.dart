/// One way to compare album and artist names everywhere: lowercase, without
/// "(Remastered)"-style brackets, punctuation turned into single spaces.
/// Letters and digits of every script count, so Cyrillic, Devanagari or CJK
/// names compare like Latin ones.
String normalizeName(String s) => s.toLowerCase().replaceAll(_brackets, '').replaceAll(_nonWord, ' ').trim();

final _brackets = RegExp(r'\s*[\(\[].*?[\)\]]');
final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Whether two artist credits name the same artist. "A" matches "A & B" or
/// "A feat. C" word for word, but "Al" doesn't match "Alan".
bool sameArtist(String a, String b) {
  final x = normalizeName(a), y = normalizeName(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;
  final (short, long) = x.length < y.length ? (x, y) : (y, x);
  return ' $long '.contains(' $short ');
}
