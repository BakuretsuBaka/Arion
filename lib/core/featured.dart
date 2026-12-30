import 'credits.dart';
import 'track.dart';

/// "(feat. A & B)", "[ft. A]", "(featuring A)".
final _bracketed = RegExp(
  r'\s*[(\[]\s*(?:feat\.?|ft\.?|featuring)\s+((?:[^()\[\]]|\([^()]*\))+?)\s*[)\]]',
  caseSensitive: false,
);

/// "(with A)", only in brackets, and not where what follows is no one:
/// "(With You)", "(with Strings)".
final _with = RegExp(
  r'\s*[(\[]\s*with\s+(?!(?:a|an|the|me|my|you|your|u|us|our|him|her|his|them|their|it|this|that|no|all|love|lyrics|intro|outro|interlude|reprise|'
  r'strings?|orchestra|choir|chorus|piano|guitar|drums|vocals?|rain|commentary|video|bonus|extended|added)\b)'
  r'((?:[^()\[\]]|\([^()]*\))+?)\s*[)\]]',
  caseSensitive: false,
);

/// The same without brackets, up to a bracket or " - ". Only with the dot, or
/// "10 ft Tall" and "Featuring Nobody" would count.
final _bare = RegExp(r'\s+(?:feat|ft)\.\s+([^()\[\]]+?)(?=\s*(?:[(\[]|\s-\s|$))', caseSensitive: false);

/// "(prod. A)", "[Prod by A]", "(produced by A)", and "prod. A" without
/// brackets.
final _producedBracketed = RegExp(
  r'\s*[(\[]\s*(?:prod\.?(?:\s+by)?|produced\s+by)\s+((?:[^()\[\]]|\([^()]*\))+?)\s*[)\]]',
  caseSensitive: false,
);
final _producedBare = RegExp(r'\s+(?:prod\.(?:\s+by)?|prod\s+by)\s+([^()\[\]]+?)(?=\s*(?:[(\[]|\s-\s|$))', caseSensitive: false);

/// A title without the guests it names, and those of them [artist] doesn't
/// credit already, each once.
({String title, List<String> guests}) featuredIn(String title, String artist) => _namedIn(title, artist, [_bracketed, _with, _bare]);

/// The same for who it says produced it.
({String title, List<String> guests}) producersIn(String title, String artist) => _namedIn(title, artist, [_producedBracketed, _producedBare]);

final _names = RegExp(r'feat|ft|with|prod', caseSensitive: false);

/// "Song feat Bo", written without the dot. Only for comparing: shown titles
/// need the dot, see [_bare]. "10 ft Tall" stays.
final _dotless = RegExp(r'(?<!\d)\s+(?:feat|ft)\s+[^()\[\]]+?(?=\s*(?:[(\[]|\s-\s|$))', caseSensitive: false);

/// A title to compare by: one source names the guests and producers in it,
/// another among the artists or not at all. The same whatever the settings
/// show, so it takes the name a song came with.
String bareTitle(String title) {
  if (!_names.hasMatch(title)) return title;
  final bare = producersIn(featuredIn(title, '').title, '').title;
  final left = bare.replaceAll(_dotless, '').trim();
  return left.isEmpty ? bare : left;
}

/// Whether two songs of one [bareTitle] name the same guests, in the title or
/// after the main artist: true with one in common, false with none, which makes
/// it another version, and null when either names nobody.
bool? sameGuests(String title, String artist, String otherTitle, String otherArtist) {
  Set<String> guests(String title, String artist) {
    final main = _nameKey(Track.primaryArtist(artist));
    final names = {
      for (final part in creditParts(artist)) if (part.isName) _nameKey(part.text),
      for (final name in featuredIn(title, '').guests) _nameKey(name),
    }..removeAll({main, ''});
    // "JAŸ-Z" and "JAY-Z" are one.
    return {
      for (final name in names)
        name.split('').map((c) => switch (_accented.indexOf(c)) { -1 => c, final i => _unaccented[i] }).join(),
    };
  }

  final a = guests(title, artist), b = guests(otherTitle, otherArtist);
  return a.isEmpty || b.isEmpty ? null : a.any(b.contains);
}

const _accented = 'àáâãäåçèéêëìíîïñòóôõöøùúûüýÿšžłńśćğ';
const _unaccented = 'aaaaaaceeeeiiiinoooooouuuuyyszlnscg';

String _nameKey(String name) => name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

({String title, List<String> guests}) _namedIn(String title, String artist, List<RegExp> patterns) {
  final found = <String>[];
  var clean = title;
  for (final pattern in patterns) {
    clean = clean.replaceAllMapped(pattern, (m) {
      found.add(m[1]!);
      return '';
    });
  }
  if (found.isEmpty) return (title: title, guests: const []);
  final have = {_nameKey(artist), for (final part in creditParts(artist)) if (part.isName) _nameKey(part.text)};
  final guests = [
    for (final credit in found)
      for (final part in creditParts(credit))
        if (part.isName && _nameKey(part.text).isNotEmpty && have.add(_nameKey(part.text))) part.text.trim(),
  ];
  clean = clean.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  return (title: clean.isEmpty ? title : clean, guests: guests);
}
