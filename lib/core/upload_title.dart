/// Artist and song out of an upload's title, for sites where the account that
/// uploaded it often isn't who the song is by.
class UploadTitle {
  /// Set from the settings.
  static bool enabled = true;

  /// "Artist - Song (Lyrics)" as artist and song, or null without a dash.
  /// The dash needs a space after it, so "Jay-Z" stays one name.
  static (String, String)? split(String title) {
    final parts = _parts(title);
    // "Song - Live" names a version of the song, not a song by "Song".
    return parts == null || _version.hasMatch(parts.$2) ? null : parts;
  }

  /// The same for a title that names [artist], who is already known, so it
  /// isn't left in the song's name: "Artist - Song", "Song - Artist", or
  /// "Artist x Guest - Song", which names more of them.
  static (String, String)? naming(String title, String artist) {
    final parts = _parts(title);
    if (parts == null) return null;
    final (first, second) = parts;
    final known = _plain(artist);
    if (known.isEmpty) return null;
    if (_plain(first) == known) return (artist, second);
    if (first.split(_between).any((name) => _plain(name) == known)) return (first, second);
    return _plain(second) == known ? (artist, first) : null;
  }

  static (String, String)? _parts(String title) {
    if (!enabled) return null;
    // Not one inside brackets, which belongs to the note there.
    final dash = _dash.allMatches(title).where((m) => !_inBrackets(title.substring(0, m.start))).firstOrNull;
    if (dash == null) return null;
    String clean(String part) => part.replaceAll(_uploadNote, '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final first = clean(title.substring(0, dash.start)), second = clean(title.substring(dash.end));
    return first.isEmpty || second.isEmpty ? null : (first, second);
  }

  /// "A - B" or "A- B", but not the "Pre- and Post-" kind of hyphen.
  static final _dash = RegExp(r'(?:\s+[-–—]|(?<=\S)[-–—](?!\s+(?:and|und|or|oder)\s))\s+', caseSensitive: false);

  static bool _inBrackets(String before) =>
      RegExp(r'[(\[【]').allMatches(before).length > RegExp(r'[)\]】]').allMatches(before).length;

  /// A name as compared: "Zilla Kami" and "ZillaKami" are one.
  static String _plain(String name) => name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  static final _between = RegExp(r'\s*,\s*|\s+(?:&|x|×|\+|and|feat\.?|ft\.?|vs\.?)\s+', caseSensitive: false);

  /// A bracket that describes the upload, not the song: "(Lyrics)",
  /// "[Official Music Video]", "(HD)". "(Remix)" or "(feat. …)" stay.
  static final _uploadNote = RegExp(
    r'[(\[【](?:[^)\]】]*\b(?:lyrics?|(?:music|official) video|official (?:music )?audio|visuali[sz]er)\b[^)\]】]*'
    r'|\s*(?:official|audio|video|hd|hq|4k|mv|m/v)\s*)[)\]】]',
    caseSensitive: false,
  );

  static final _version = RegExp(
    r'^(?:remaster(?:ed)?(?: \d{4})?|\d{4} remaster(?:ed)?|live|remix|radio edit|instrumental|acoustic|slowed(?: ?[+&] ?reverb)?|sped up)$',
    caseSensitive: false,
  );
}
