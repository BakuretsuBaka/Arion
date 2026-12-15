import 'track.dart';

/// One part of an artist line: a name, or what stands between two names.
typedef CreditPart = ({String text, bool isName});

/// "&" before "the", "his", "her" or "Sons" belongs to a band's name, and an
/// "x" before "&" or "feat" to a person's ("Lil Nas X & …").
final _between = RegExp(
  r'\s*,\s*|\s+&\s+(?!(?:the|his|her|sons)\b)|\s+(?:feat|ft)\.?\s+|\s+featuring\s+'
  r'|\s+[x×]\s+(?!&|,|feat\b|ft\b)',
  caseSensitive: false,
);

/// "A, B & C" as the names and what joins them, nothing lost.
List<CreditPart> creditParts(String artists) {
  final lower = artists.toLowerCase();
  final whole = [
    for (final name in Track.wholeArtistNames)
      for (var i = lower.indexOf(name); i >= 0; i = lower.indexOf(name, i + 1)) (i, i + name.length),
  ];
  final parts = <CreditPart>[];
  var start = 0;
  for (final m in _between.allMatches(artists)) {
    if (whole.any((w) => m.start >= w.$1 && m.end <= w.$2)) continue;
    if (m.start > start) parts.add((text: artists.substring(start, m.start), isName: true));
    parts.add((text: m[0]!, isName: false));
    start = m.end;
  }
  if (start < artists.length) parts.add((text: artists.substring(start), isName: true));
  return parts;
}
