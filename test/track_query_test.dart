import 'package:arion/core/track.dart';
import 'package:arion/core/track_query.dart';
import 'package:flutter_test/flutter_test.dart';

Track _t(String title, TrackOrigin origin) => Track(id: title, title: title, origin: origin, artist: 'Someone');

void main() {
  final tracks = [
    _t('Alpha', TrackOrigin.musify),
    _t('Beta', TrackOrigin.youtube),
    _t('Gamma', TrackOrigin.local),
  ];
  List<String> find(String q) => [for (final t in tracks.where(trackMatcher(q))) t.title];

  test('source: keeps songs from a source, with or without words', () {
    expect(find('source:musify'), ['Alpha']);
    expect(find('Source:YT'), ['Beta']);
    expect(find('source:youtubemusic'), ['Beta']);
    expect(find('source:musify source:local'), ['Alpha', 'Gamma']);
    expect(find('someone source:local'), ['Gamma']);
    expect(find('alpha source:local'), isEmpty);
    expect(find('source:nothing'), isEmpty);
    expect(find('source:'), ['Alpha', 'Beta', 'Gamma']);
  });
}
