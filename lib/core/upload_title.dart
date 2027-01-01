import 'dart:async';

import 'track.dart';

/// Whether [t]'s artist was named by a music catalogue or the file's tags,
/// not by whoever uploaded it. A YouTube upload has no album of its own.
bool isCatalogueCredit(Track t) => switch (t.origin) {
  TrackOrigin.local || TrackOrigin.saavn || TrackOrigin.musify || TrackOrigin.bandcamp || TrackOrigin.listenfree || TrackOrigin.hifi || TrackOrigin.netease || TrackOrigin.khinsider || TrackOrigin.zophar => true,
  TrackOrigin.youtube => t.albumId != null,
  _ => false,
};

/// Artist and song out of an upload's title, for sites where the account that
/// uploaded it often isn't who the song is by.
class UploadTitle {
  /// Set from the settings.
  static bool enabled = true;

  /// Songs from someone's upload that were named anew from its title.
  static final renamed = Expando<bool>();

  /// Artists the listener follows, and the artist credits in their library,
  /// each with whether it comes from a catalogue rather than someone's upload.
  static Iterable<String> Function() followed = () => const [];
  static Iterable<(String, bool)> Function() credits = () => const [];

  /// Set from the settings: a title is only split once the artist it would
  /// name is known to exist. [exists] looks one up.
  static bool verify = false;
  static Future<bool> Function(String name)? exists;
  static final _found = <String>{};

  /// Looks up the artists [titles] would be split at, before they are.
  static Future<void> check(Iterable<String> titles) async {
    final lookup = exists;
    if (!enabled || !verify || lookup == null) return;
    final names = <String>{
      for (final title in titles)
        if (_blind(title) case (final artist, _) when !_confirmed(artist)) _first(artist),
    }.toList();
    // A few at a time: a page of results asks about many.
    for (var i = 0; i < names.length; i += 4) {
      await Future.wait([
        for (final name in names.skip(i).take(4))
          () async {
            try {
              if (await lookup(name).timeout(const Duration(seconds: 5))) _found.add(name.toLowerCase());
            } catch (_) {
              // Not known, so not split; asked again another time.
            }
          }(),
      ]);
    }
  }

  /// The first of "A x B": the one who has to exist.
  static String _first(String artist) => artist.split(_between).first.trim();

  /// Looked up, followed, or named by a catalogue in the library. Another
  /// upload's split doesn't count.
  static bool _confirmed(String artist) {
    bool known(String name) =>
        _found.contains(name.toLowerCase()) || (_counted[name.toLowerCase()]?.values.any((w) => w >= 1 << 20) ?? false);
    return known(artist) || known(_first(artist));
  }

  static Map<String, Map<String, int>>? _counts;

  /// [_count], once for all titles looked at in one go.
  static Map<String, Map<String, int>> get _counted {
    if (_counts case final counts?) return counts;
    scheduleMicrotask(() => _counts = null);
    return _counts = _count();
  }

  /// Every spelling the library has, by lowercase name, with its weight.
  static Map<String, Map<String, int>> _count() {
    final counts = <String, Map<String, int>>{};
    void count(String name, int weight) {
      final spellings = counts.putIfAbsent(name.toLowerCase(), () => {});
      spellings[name] = (spellings[name] ?? 0) + weight;
    }

    // A catalogue's spelling comes first, then a followed artist's, and an
    // upload's only when there is nothing else.
    for (final name in followed()) {
      count(name.trim(), 1 << 20);
    }
    for (final (credit, official) in credits()) {
      final names = credit.split(_between);
      for (final name in {credit, ...names}) {
        count(name.trim(), official ? 1 << 30 : 1);
      }
    }
    return counts;
  }

  /// Artist and song of an upload: the artist [given] for it, else the one
  /// its title names, else the [account] it came from.
  static (String, String) of(String title, {String? given, String? account}) {
    String? text(String? v) => v == null || v.trim().isEmpty ? null : v.trim();
    final who = text(given), by = text(account);
    // Sites often fill the artist in with the account's own name.
    final (String, String)? named = who != null && who.toLowerCase() != by?.toLowerCase()
        ? naming(title, who) ?? (who, title)
        : (by == null ? null : naming(title, by)) ?? split(title);
    var (artist, song) = named ?? (by ?? 'Unknown artist', title);
    // Split or not, the song's name is rid of notes on the upload.
    song = clean(song);
    return (spelled(artist), song);
  }

  /// [title] without "(Music Video)", "[Lyrics]" and the like, which describe
  /// the upload. A title that is nothing else stays.
  static String clean(String title) {
    if (!enabled) return title;
    final left = _strip(title);
    return left.isEmpty ? title : left;
  }

  static String _strip(String text) => text.replaceAll(_uploadNote, '').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// [artist] with the capitals the listener already has for that name, each
  /// name of "A x B" on its own. Names spelled otherwise are left alone.
  static String spelled(String artist) {
    if (!enabled) return artist;
    final counts = _counted;
    String? known(String name) {
      final spellings = counts[name.toLowerCase()]?.entries;
      if (spellings == null) return null;
      // The most used one; between equals, not the all-lowercase one.
      int capitals(String s) => s == s.toLowerCase() ? 0 : 1;
      return spellings.reduce((a, b) {
        final more = b.value != a.value ? b.value > a.value : capitals(b.key) > capitals(a.key);
        return more ? b : a;
      }).key;
    }

    return known(artist) ?? artist.splitMapJoin(_between, onNonMatch: (name) => known(name) ?? name);
  }

  /// "Artist - Song (Lyrics)" as artist and song, or null without a dash.
  /// The dash needs a space after it, so "Jay-Z" stays one name.
  static (String, String)? split(String title) {
    final parts = _blind(title);
    return parts == null || (verify && !_confirmed(parts.$1)) ? null : parts;
  }

  static (String, String)? _blind(String title) {
    final parts = _parts(title);
    // "Song - Live" names a version of the song, not a song by "Song".
    return parts == null || _number.hasMatch(parts.$1) || _version.hasMatch(parts.$2) ? null : parts;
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
    final first = _strip(title.substring(0, dash.start)), second = _strip(title.substring(dash.end));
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
    r'^(?:(?:\d{4} )?remaster(?:ed)?(?: (?:\d{4}|version))?'
    r'|live(?: (?:at|from|in|version)\b.*)?'
    r'|(?:(?:original|extended|radio|club|single|album) )(?:mix|edit|version)'
    r'|.+ remix|remix|instrumental|acoustic(?: version)?|slowed(?: ?[+&] ?reverb)?|sped up'
    r'|from ["“\x27].*|(?:pt\.?|part) (?:\d+|[ivx]+))$',
    caseSensitive: false,
  );

  /// A track or episode number in front, not an artist like "311" or "702".
  static final _number = RegExp(
    r'^(?:0\d*|\d+\.|(?:track|episode|ep\.?|chapter|part|vol\.?|disc|cd) ?\d+)$',
    caseSensitive: false,
  );
}
