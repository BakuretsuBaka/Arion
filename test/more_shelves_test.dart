import 'package:arion/sources/bandcamp.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Bandcamp’s best sellers are read, without pages elsewhere', () {
    final found = BandcampSource.bestSellers({
      'results': [
        {'title': 'Tides', 'itemUrl': 'https://band.bandcamp.com/album/tides?from=discover_page', 'primaryImage': {'imageId': 42}, 'albumArtist': null, 'bandName': 'The Band'},
        {'title': 'Elsewhere', 'itemUrl': 'https://example.com/album/x'},
        {'itemUrl': 'https://band.bandcamp.com/album/untitled'},
      ],
    });
    expect(found, hasLength(1));
    expect(found.single.subtitle, 'The Band');
    expect(found.single.collectionId, 'https://band.bandcamp.com/album/tides');
    expect(found.single.artUrl, BandcampSource.art(42));
  });

  test('only SoundCloud’s curated row becomes a shelf of playlists', () {
    Map<String, dynamic> row(String urn, String title) => {
      'urn': urn,
      'items': {
        'collection': [
          {'title': title, 'permalink_url': 'https://soundcloud.com/x/sets/$title', 'user': {'username': 'Scenes'}},
          {'title': 'no page'},
        ],
      },
    };
    final found = SoundCloudSource.curatedSets([
      row('soundcloud:selections:buzzing', 'buzz'),
      row('soundcloud:selections:personalised-curated-global', 'dreams'),
    ]);
    expect(found.map((r) => r.title), ['dreams']);
    expect(found.single.kind, ResultKind.collection);
    expect(found.single.collectionType, 'playlist');
  });
}
