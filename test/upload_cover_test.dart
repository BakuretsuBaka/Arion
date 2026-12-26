import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/core/upload_title.dart';
import 'package:arion/services/song_details.dart';
import 'package:arion/sources/site_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const frame = 'https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg';
  const cover = 'https://cdn.example/cover-xl.jpg';

  Track pasted({String title = 'The Band - Low Tide (Lyrics)', String? account = 'MusicOnly', String art = frame}) => SiteLink.fromInfo({
        'id': 'abcdefghijk',
        'title': title,
        'uploader': ?account,
        'duration': 117,
        'thumbnail': art,
        'extractor_key': 'Youtube',
      }, 'https://www.youtube.com/watch?v=abcdefghijk');

  SongDetails details(List<String> asked, {bool found = true}) => SongDetails(
        spacing: Duration.zero,
        get: (uri) async {
          asked.add(uri.host);
          return jsonEncode(uri.host == 'api.deezer.com'
              ? {
                  'data': [
                    if (found)
                      {'title': 'Low Tide', 'artist': {'name': 'The Band'}, 'duration': 116, 'album': {'id': 1, 'title': 'Low Tide', 'cover_xl': cover}},
                  ]
                }
              : {'results': []});
        },
      );

  test('an upload named from its title gets the song’s cover for its video frame', () async {
    final song = pasted();
    expect([song.artist, song.title], ['The Band', 'Low Tide']);
    final asked = <String>[];
    final covered = await details(asked).withUploadCover(song);
    expect(covered.artUrl, cover);
    expect(covered.id, song.id);
  });

  test('it stays as it is when nothing matches', () async {
    final asked = <String>[];
    expect((await details(asked, found: false).withUploadCover(pasted())).artUrl, frame);
    expect(asked, ['api.deezer.com', 'itunes.apple.com']);
  });

  test('nothing is asked for a song that wasn’t renamed or has a real cover', () async {
    final asked = <String>[];
    final kept = details(asked);
    await kept.withUploadCover(pasted(title: 'Low Tide', account: 'The Band'));
    await kept.withUploadCover(pasted(art: 'https://i1.sndcdn.com/artworks-x.jpg'));
    expect(asked, isEmpty);
    expect(UploadTitle.renamed[pasted(title: 'Low Tide', account: 'The Band')], isNull);
  });
}
