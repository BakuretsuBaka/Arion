/// Letters as most people type them: "Beyoncé" as "beyonce", "Don’t" as
/// "dont". Lowercase, without accents and apostrophes; only for comparing.
String foldText(String s) {
  final lower = s.toLowerCase();
  // Most names need nothing more.
  if (!_odd.hasMatch(lower)) return lower;
  return lower.replaceAllMapped(_odd, (m) => _plain[m[0]] ?? '');
}

const _from = 'àáâãäåāăąçćĉċčďđèéêëēĕėęěĝğġģĥħìíîïĩīĭįıĵķĺļľłñńņňòóôõöøōŏőŕŗřśŝşšșţťțùúûüũūŭůűųŵýÿŷźżž';
const _to = 'aaaaaaaaacccccddeeeeeeeeegggghhiiiiiiiiijkllllnnnnooooooooorrrssssstttuuuuuuuuuuwyyyzzz';

final _plain = {
  for (var i = 0; i < _from.length; i++) _from[i]: _to[i],
  'æ': 'ae', 'œ': 'oe', 'ß': 'ss', 'þ': 'th', 'ð': 'd',
};

/// Those letters, loose accents (as macOS writes file names), apostrophes.
final _odd = RegExp('[æœßþð$_from\u0300-\u036f\'’‘ʼ`´]');
