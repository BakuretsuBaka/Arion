/// Artist and song out of an upload's title, for sites where the account that
/// uploaded it often isn't who the song is by.
class UploadTitle {
  /// Set from the settings.
  static bool enabled = true;

  /// "Artist - Song (Lyrics)" as artist and song, or null without a dash.
  /// The dash needs spaces around it, so "Jay-Z" stays one name.
  static (String, String)? split(String title) {
    if (!enabled) return null;
    final dash = RegExp(r'\s+[-–—]\s+').firstMatch(title);
    if (dash == null) return null;
    String clean(String part) => part.replaceAll(_uploadNote, '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final artist = clean(title.substring(0, dash.start)), song = clean(title.substring(dash.end));
    // "Song - Live" names a version of the song, not a song by "Song".
    return artist.isEmpty || song.isEmpty || _version.hasMatch(song) ? null : (artist, song);
  }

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
