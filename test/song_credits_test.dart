import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/song_credits.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track song(String title, {String id = 'saavn:x', String artist = 'Ann', int seconds = 200}) =>
      Track(id: id, title: title, artist: artist, origin: TrackOrigin.saavn, duration: Duration(seconds: seconds));

  test('YouTube Music\'s credits dialog is read section by section', () {
    Map<String, dynamic> section(String title, List<String> runs) => {
          'dismissableDialogContentSectionRenderer': {
            'title': {'runs': [{'text': title}]},
            'subtitle': {'runs': [for (final r in runs) {'text': r}]},
          },
        };
    final read = YouTubeMusicSource.parseCredits({
      'sections': [
        section('Written by', ['Ann']),
        section('Produced by', ['Bo', '\n', 'Cy']),
        section('Performed by', []),
      ],
    });
    expect([for (final s in read) (s.role, s.names.join('+'))], [('Written by', 'Ann'), ('Produced by', 'Bo+Cy')]);
  });

  test('only the same song counts, not another version or length', () {
    final wanted = song('Lantern');
    expect(CreditsLookup.sameSongIn(wanted, [song('Lantern (Live)'), song('Lantern', seconds: 260), song('Lantern', artist: 'Someone')]), isNull);
    expect(CreditsLookup.sameSongIn(wanted, [song('Lantern (Live)'), song('Lantern', id: 'yt:right', seconds: 202)])?.id, 'yt:right');
  });

  test('a JioSaavn song falls back to JioSaavn', () async {
    final lookup = CreditsLookup(
      get: (_) async => jsonEncode({
        'songs': [
          {
            'more_info': {
              'artistMap': {
                'artists': [
                  {'name': 'Mel', 'role': 'music'},
                  {'name': 'Ann', 'role': 'singer'},
                  {'name': 'Mel', 'role': 'lyricist'},
                ],
              },
            },
          },
        ],
      }),
    );
    final found = await lookup.of(song('Lantern'));
    expect(found?.service, 'JioSaavn');
    expect([for (final s in found!.sections) s.role], ['Performed by', 'Music', 'Lyrics']);
    expect((await lookup.of(song('Lantern', id: 'listenfree:x')))?.service, 'JioSaavn');
    expect(await lookup.of(song('Lantern', id: 'musify:1')), isNull);
  });
}
