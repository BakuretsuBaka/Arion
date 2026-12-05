import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;

import '../core/track.dart';
import 'source.dart';

/// Search results from musify.club. Musify only serves audio to signed-in
/// users, so results open the track page on the site.
class MusifySource extends OnlineSource {
  static const base = 'https://musify.club';

  @override
  String get id => 'musify';
  @override
  String get name => 'Musify';
  @override
  String get description => 'musify.club — opens tracks on the site (sign-in required to play)';
  @override
  bool get streamable => false;

  @override
  IconData get icon => Icons.library_music_rounded;

  @override
  Future<List<OnlineResult>> search(String query) async {
    final doc = html.parse(await getText(Uri.parse('$base/search?searchText=${Uri.encodeQueryComponent(query)}')));
    final out = <OnlineResult>[];
    final seen = <String>{};
    for (final row in doc.querySelectorAll('.playlist__item[data-song-id]')) {
      final id = row.attributes['data-song-id']!;
      if (!seen.add(id)) continue;
      final title = (row.attributes['data-name'] ?? row.querySelector('.tracklist__title a')?.text ?? '').trim();
      final artist = (row.attributes['data-artist'] ?? row.querySelector('.tracklist__artist a')?.text ?? '').trim();
      final href = row.querySelector('.tracklist__title a')?.attributes['href'];
      final art = row.querySelector('[data-art]')?.attributes['data-art'] ?? row.querySelector('img')?.attributes['src'];
      final durText = row.querySelector('[data-duration]')?.attributes['data-duration'];
      final duration = _parse(durText);
      final page = href == null ? null : (href.startsWith('http') ? href : '$base$href');
      out.add(OnlineResult(
        title: title.isEmpty ? 'Unknown' : title,
        subtitle: artist,
        kind: ResultKind.link,
        artUrl: art,
        duration: duration,
        pageUrl: page,
        track: Track(
          id: 'musify:$id',
          title: title,
          artist: artist.isEmpty ? 'Unknown artist' : artist,
          origin: TrackOrigin.musify,
          artUrl: art,
          duration: duration,
          pageUrl: page,
        ),
      ));
    }
    return out;
  }

  static Duration? _parse(String? s) {
    if (s == null) return null;
    final p = s.split(':').map(int.tryParse).toList();
    if (p.any((e) => e == null)) return null;
    var secs = 0;
    for (final v in p) {
      secs = secs * 60 + v!;
    }
    return Duration(seconds: secs);
  }
}
