import '../core/remix.dart';
import 'arion_server.dart';

enum CodeKind { album, playlist, artist, show }

/// An Arion code: a song as a link to a small page on GitHub Pages (docs/s/
/// in the repo), shown as a QR code. Everything is in the part after "#",
/// which browsers don't send to the server. It names the song, so it works
/// whatever sources the other person has; the link of the source it came from
/// is only a shortcut.
class SongCode {
  const SongCode({required this.title, required this.artist, this.duration, this.link, this.kind, this.fx, this.remixTitle, this.remixArtist});

  /// Null for a song or episode; else the code is for a page, and [title] is
  /// its name.
  final CodeKind? kind;

  final String title;
  final String artist;
  final Duration? duration;
  final String? link;

  /// A remix's effects, and its own name; [title], [artist], [duration] and
  /// [link] stay the original's, so an older Arion plays that.
  final RemixFx? fx;
  final String? remixTitle;
  final String? remixArtist;

  /// One letter a setting, and only those that differ from none.
  static const _letters = {'s': 'speed', 'p': 'pitch', 'v': 'reverb', 'c': 'decay', 'b': 'bass', 't': 'treble', 'a': 'startMs', 'e': 'endMs', 'i': 'fadeInMs', 'o': 'fadeOutMs'};

  static String _pack(RemixFx fx) {
    final j = fx.toJson(), none = const RemixFx().toJson();
    String number(Object? v) => (v as num) == v.roundToDouble() ? '${v.round()}' : '${double.parse(v.toStringAsFixed(3))}';
    return [
      for (final MapEntry(key: letter, value: name) in _letters.entries)
        if (j[name] != null && j[name] != none[name]) '$letter${number(j[name])}',
      if (!fx.preservePitch) 'k0',
    ].join('_');
  }

  static RemixFx _unpack(String packed) {
    final j = <String, Object>{};
    for (final part in packed.split('_')) {
      if (part.isEmpty) continue;
      if (part == 'k0') j['keepPitch'] = false;
      final name = _letters[part[0]], v = num.tryParse(part.substring(1));
      if (name != null && v != null) j[name] = v;
    }
    // Holds every value to its range.
    return RemixFx.fromJson(j);
  }

  static String get prefix => '${ArionServer.base}/s/#';

  /// Longer codes get fine to scan off a screen: past the first length the
  /// link is left out, and only past the second are names cut.
  static const _longest = 500, _longestNames = 750;

  /// Punctuation a sentence may put right after a link.
  static final _after = RegExp(r'[)\]}>.,;:!?"\x27»”’]+$');

  static const _longestName = 300;

  String encode() {
    // song.link's address for it is no use here: the song's own page is.
    final page = link?.replaceFirst(RegExp(r'^https://song\.link/(?=https?://)'), '');
    String build(String? link, [int? names]) {
      // Never longer than [decode] takes, whatever room the link leaves.
      String short(String s) {
        final cut = String.fromCharCodes(s.trim().runes.take(names ?? _longestName));
        return cut.length <= _longestName ? cut : String.fromCharCodes(cut.runes.take(_longestName ~/ 2));
      }
      final query = Uri(queryParameters: {
        't': short(title),
        if (artist.trim().isNotEmpty) 'a': short(artist),
        if (duration case final d? when d > Duration.zero) 'd': '${d.inSeconds}',
        'u': ?link,
        'k': ?kind?.name,
        if (fx case final fx?) 'x': _pack(fx),
        if (fx != null && remixTitle != null) 'r': short(remixTitle!),
        if (fx != null && remixArtist != null) 'ra': short(remixArtist!),
      }).query;
      // Written out, so reading can drop what follows a link in a sentence.
      return prefix + query.replaceFirstMapped(_after, (m) => [for (final c in m[0]!.codeUnits) '%${c.toRadixString(16).toUpperCase().padLeft(2, '0')}'].join());
    }

    final whole = build(page);
    if (whole.length <= _longest) return whole;
    final unlinked = build(null);
    if (unlinked.length <= _longestNames) return unlinked;
    for (final names in const [100, 60]) {
      for (final link in [page, null]) {
        final cut = build(link, names);
        if (cut.length <= _longest) return cut;
      }
    }
    return build(null, 40);
  }

  static final _code = RegExp(r'(?:arion:(?://)?song/|(?:github\.io/Arion|arion\.feliko\.de)/s/?#)(\S+)', caseSensitive: false);

  /// The song in [text] (a link, or a message holding one), else null.
  static SongCode? decode(String text) {
    final m = _code.firstMatch(text);
    if (m == null) return null;
    try {
      final q = Uri.splitQueryString(m[1]!.replaceFirst(_after, ''));
      final title = (q['t'] ?? '').trim(), artist = (q['a'] ?? '').trim();
      if (title.isEmpty || title.length > _longestName || artist.length > _longestName) return null;
      final seconds = int.tryParse(q['d'] ?? '');
      // Anyone can write a code: only a web address is taken from it.
      final link = Uri.tryParse(q['u'] ?? '');
      String? named(String key) {
        final v = (q[key] ?? '').trim();
        return v.isEmpty || v.length > _longestName ? null : v;
      }
      return SongCode(
        fx: q.containsKey('x') ? _unpack(q['x']!) : null,
        remixTitle: named('r'),
        remixArtist: named('ra'),
        kind: CodeKind.values.asNameMap()[q['k']],
        title: title,
        artist: artist,
        duration: seconds != null && seconds > 0 && seconds < 24 * 3600 ? Duration(seconds: seconds) : null,
        link: link != null && const {'http', 'https'}.contains(link.scheme) && link.host.isNotEmpty ? link.toString() : null,
      );
    } catch (_) {
      return null;
    }
  }
}
