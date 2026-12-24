import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/deezer_catalog.dart';
import 'package:arion/services/song_details.dart';
import 'package:arion/services/song_match.dart';
import 'package:flutter_test/flutter_test.dart';

/// Moving guests and producers out of a title only changes what is shown:
/// lookups still find the song by the names it came with.
void main() {
  const length = Duration(seconds: 200);
  Track song(String title) => Track(
      id: 'a', title: title, artist: 'Ann', origin: TrackOrigin.local, uri: '/a.mp3', path: '/a.mp3', duration: length);

  DeezerCatalog deezer(String title) => DeezerCatalog(
      get: (_) async => jsonEncode({
            'data': [
              {'title': title, 'duration': 200, 'artist': {'name': 'Ann'}, 'album': {'id': 1, 'title': 'Night', 'cover_xl': 'https://x/c.jpg'}},
            ],
          }));

  List<Map> apple(String title) => [
        {'trackName': title, 'artistName': 'Ann', 'collectionName': 'Night', 'artworkUrl100': 'https://x/100x100bb.jpg', 'trackTimeMillis': 200000},
      ];

  setUp(() => Track.featured = Track.producers = 'move');
  tearDown(() => Track.featured = Track.producers = 'off');

  for (final title in const ['Lantern (feat. Bo)', 'Lantern (featuring Bo)', 'Lantern (with Bo)', 'Lantern (prod. Bo)']) {
    test('$title is found as the source names it', () async {
      final t = song(title);
      expect(t.title, 'Lantern');
      expect((await deezer(title).albumOf(t))?.cover, isNotNull);
      expect(SongDetails.match(t, apple(title)), isNotNull);
      expect(matchScore('Ann - $title', t, duration: length), greaterThan(0.9));
      final own = librarySongLookup([t], hasFile: (_) => true, isLiked: (_) => false);
      expect(own(title, 'Ann', length), isNotNull);
    });

    test('$title is found where the other side leaves the names out', () async {
      final t = song(title);
      expect((await deezer('Lantern').albumOf(t))?.cover, isNotNull);
      expect(SongDetails.match(t, apple('Lantern')), isNotNull);
      expect(matchScore('Ann - Lantern', t, duration: length), greaterThan(0.9));
      final own = librarySongLookup([t], hasFile: (_) => true, isLiked: (_) => false);
      expect(own('Lantern', 'Ann', length), isNotNull);
    });
  }
}
