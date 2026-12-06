import 'package:arion/sources/musify.dart';
import 'package:html/parser.dart' as html;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses the player stream-url response', () {
    const body = '{"url":"https://39s.musify.club/get/69/2558402/28554976/1/believer-unite.mp3?expires=1796482094&amp;sig=abc",'
        '"title":"Believer - Unite","cover":"https://41s.musify.club/img/70/839987/40552190.jpg","trackUrl":"/track/believer-unite-463644"}';
    expect(MusifySource.parseStreamUrl(body),
        'https://39s.musify.club/get/69/2558402/28554976/1/believer-unite.mp3?expires=1796482094&sig=abc');
  });

  test('missing url gives null', () {
    expect(MusifySource.parseStreamUrl('{"error":"nope"}'), isNull);
  });

  test('finds artists and releases on Musify pages', () {
    final artists = MusifySource.parseArtists(html.parse('''
      <a href="/artist/daft-punk-40" title="Daft Punk" data-entity-type="artist"><img src="https://x/y.jpg"></a>
      <div class="contacts__item"><a title="Stardust" href="/artist/stardust-3235"><strong>Stardust</strong></a></div>
      <div class="contacts__item"><a title="Daft Punk" href="/artist/daft-punk-40"></a></div>'''));
    expect(artists.map((a) => a.title), ['Daft Punk', 'Stardust']);
    expect(artists.first.collectionId, '/artist/daft-punk-40');
    final releases = MusifySource.parseReleases(html.parse('''
      <article class="release-thumbnail"><a class="release-thumbnail__cover" href="/release/a-1"></a>
      <h3 class="release-thumbnail__title"><a href="/release/a-1">Discovery</a></h3>
      <a class="release-thumbnail__year">2001</a></article>'''));
    expect(releases.single.title, 'Discovery');
    expect(releases.single.subtitle, '2001');
    expect(releases.single.pageUrl, 'https://musify.club/release/a-1');
  });
}
