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
  final genred = [
    Track(id: 'p', title: 'Poppy', origin: TrackOrigin.local, artist: 'A', genres: const ['Pop']),
    Track(id: 'k', title: 'Kay', origin: TrackOrigin.local, artist: 'A', genres: const ['K-Pop', 'Dance']),
    Track(id: 'h', title: 'Hippy', origin: TrackOrigin.local, artist: 'A', genres: const ['Hip-Hop/Rap']),
    Track(id: 'n', title: 'None', origin: TrackOrigin.local, artist: 'A'),
  ];
  List<String> genre(String q, {List<String> Function(Track)? genresOf}) =>
      [for (final t in genred.where(trackMatcher(q, genresOf: genresOf))) t.title];

  test('genre: keeps songs of a genre, however it is spelled', () {
    expect(genre('genre:pop'), ['Poppy', 'Kay']);
    expect(genre('Genre:POP'), ['Poppy', 'Kay']);
    expect(genre('genre:k-pop'), ['Kay']);
    expect(genre('genre:hiphop'), ['Hippy']);
    expect(genre('genre:hip-hop/rap'), ['Hippy']);
    expect(genre('genre:pop genre:rap'), ['Poppy', 'Kay', 'Hippy']);
    expect(genre('kay genre:pop'), ['Kay']);
    expect(genre('poppy genre:rap'), isEmpty);
    expect(genre('genre:jazz'), isEmpty);
    expect(genre('genre:'), ['Poppy', 'Kay', 'Hippy', 'None']);
    // What was looked up counts too.
    expect(genre('genre:jazz', genresOf: (t) => t.id == 'n' ? ['Jazz'] : t.genres), ['None']);
  });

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

  test('artist: and album: look in that field only', () {
    Track song(String title, String artist, String album) => Track(id: title, title: title, artist: artist, album: album, origin: TrackOrigin.local);
    final all = [
      song('One', 'ZillaKami', '17'),
      song('Two', 'Juice WRLD', 'Summer of 2017'),
      song('ZillaKami', 'Someone', 'Other'),
    ];
    List<String> find(String q) => [for (final t in all.where(trackMatcher(q))) t.title];
    expect(find('artist:zillakami'), ['One']);
    expect(find('artist:zilla'), ['One']);
    expect(find('album:17'), ['One']);
    expect(find('artist:"juice wrld"'), ['Two']);
    expect(find('artist:juice wrld'), ['Two']);
    expect(find('artist:zillakami album:other'), isEmpty);
    expect(find('artist:'), ['One', 'Two', 'ZillaKami']);
    expect(FieldQuery('artist:"juice wrld" album:17 live').plain, 'juice wrld 17 live');
  });
}
