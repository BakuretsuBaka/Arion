import 'track.dart';

/// One part of an artist line: a name, or what stands between two names.
typedef CreditPart = ({String text, bool isName});

/// What stands between two names. An "x" before "&" or "feat" belongs to a
/// person's name ("Lil Nas X & …").
final _between = RegExp(
  r'\s*,\s*|\s+&\s+|\s+(?:feat|ft)\.?\s+|\s+featuring\s+'
  r'|\s+[x×]\s+(?!&|,|feat\b|ft\b)',
  caseSensitive: false,
);

/// An "&" before "the", "his", "her" or "Sons" is more likely part of a band's
/// name ("Florence & The Machine") than a collaboration, so it joins until the
/// catalog has said that pair is no one act ([Track.notWholeArtistNames]).
final _keepsTogether = RegExp(r'\s+&\s+(?:the|his|her|sons)\b', caseSensitive: false);

/// "A, B & C" as the names and what joins them, nothing lost.
List<CreditPart> creditParts(String artists) {
  final lower = artists.toLowerCase();
  final whole = [
    for (final name in Track.wholeArtistNames)
      for (var i = lower.indexOf(name); i >= 0; i = lower.indexOf(name, i + 1)) (i, i + name.length),
  ];
  final parts = <CreditPart>[];
  var start = 0;
  final every = _between.allMatches(artists).toList();
  for (final (i, m) in every.indexed) {
    if (whole.any((w) => m.start >= w.$1 && m.end <= w.$2)) continue;
    if (_keepsTogether.matchAsPrefix(artists, m.start) != null) {
      // The two names it would join, as the catalog was asked about them.
      final pair = artists.substring(i == 0 ? 0 : every[i - 1].end, i == every.length - 1 ? artists.length : every[i + 1].start);
      if (!Track.notWholeArtistNames.contains(pair.trim().toLowerCase())) continue;
    }
    if (m.start > start) parts.add((text: artists.substring(start, m.start), isName: true));
    parts.add((text: m[0]!, isName: false));
    start = m.end;
  }
  if (start < artists.length) parts.add((text: artists.substring(start), isName: true));
  return parts;
}
