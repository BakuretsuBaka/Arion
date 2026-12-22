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

/// Every place [credit] could be cut: the name on either side, what stands
/// between, and whether it is cut there now.
List<({String left, String joiner, String right, bool split})> creditJoins(String credit) {
  final every = _between.allMatches(credit).toList();
  final cuts = <int>{};
  var at = 0;
  for (final part in creditParts(credit)) {
    if (!part.isName) cuts.add(at);
    at += part.text.length;
  }
  return [
    for (final (i, m) in every.indexed)
      (
        left: credit.substring(i == 0 ? 0 : every[i - 1].end, m.start),
        joiner: m[0]!,
        right: credit.substring(m.end, i == every.length - 1 ? credit.length : every[i + 1].start),
        split: cuts.contains(m.start),
      ),
  ];
}

/// Your lists of names (lowercase) that are one artist and that are not, after
/// choosing [separate] for each of [creditJoins].
(Set<String>, Set<String>) decideArtists(String credit, List<bool> separate, Set<String> together, Set<String> apart) {
  final every = _between.allMatches(credit).toList();
  final now = creditJoins(credit);
  final one = {...together}, not = {...apart};
  if ([for (var j = 0; j < every.length; j++) separate[j] != now[j].split].every((changed) => !changed)) return (one, not);
  // Each stretch of two or more names, from name a to name b.
  for (var a = 0; a < every.length; a++) {
    for (var b = a + 1; b <= every.length; b++) {
      final name = credit.substring(a == 0 ? 0 : every[a - 1].end, b == every.length ? credit.length : every[b].start).trim().toLowerCase();
      if ([for (var j = a; j < b; j++) separate[j]].contains(true)) {
        final joined = Track.wholeArtistNames.contains(name) || one.remove(name) ||
            // "Florence & The Machine" holds together until told otherwise.
            b == a + 1 && _keepsTogether.matchAsPrefix(credit, every[a].start) != null;
        if (joined) not.add(name);
      } else {
        not.remove(name);
        // Only a whole run of joined names is one artist, not each piece.
        if ((a == 0 || separate[a - 1]) && (b == every.length || separate[b])) one.add(name);
      }
    }
  }
  return (one, not);
}
