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

  test('year:, length:, explicit:, title: and format: filter songs', () {
    Track song(String title, {int? year, int seconds = 200, bool explicit = false, String? path}) =>
        Track(id: title, title: title, artist: 'A', year: year, duration: Duration(seconds: seconds), explicit: explicit, path: path, origin: TrackOrigin.local);
    final all = [
      song('Old', year: 1999, seconds: 400, path: '/m/old.flac'),
      song('New', year: 2018, explicit: true, path: '/m/new.mp3'),
      song('Undated'),
    ];
    List<String> find(String q) => [for (final t in all.where(trackMatcher(q))) t.title];
    expect(find('year:2018'), ['New']);
    expect(find('year:1990-2000'), ['Old']);
    expect(find('year:>2000'), ['New']);
    expect(find('year:20'), ['Old', 'New', 'Undated']);
    expect(find('length:>5:00'), ['Old']);
    expect(find('length:<5'), ['New', 'Undated']);
    expect(find('explicit:yes'), ['New']);
    expect(find('explicit:no'), ['Old', 'Undated']);
    expect(find('title:undat'), ['Undated']);
    expect(find('format:flac'), ['Old']);
    // A downloaded song's file is known to the library, not to the song.
    FieldQuery.fileOf = (t) => t.title == 'Undated' ? '/downloads/undated.M4A' : t.path;
    expect(find('format:m4a'), ['Undated']);
    expect(find('format:flac'), ['Old']);
    FieldQuery.fileOf = null;
    expect([for (final t in all.where(trackMatcher('year:2001', yearOf: (t) => t.title == 'Undated' ? 2001 : t.year))) t.title], ['Undated']);
    expect(FieldQuery('title:new year:2018 live').plain, 'new live');
  });

  test('console: keeps game soundtracks of that console, however it is written', () {
    final fields = FieldQuery('hover racer console:"super nintendo"');
    expect(fields.plain, 'hover racer');
    expect(fields.isEmpty, isFalse);
    expect(fields.console('Nintendo SNES (SPC)'), isTrue);
    expect(fields.console('Nintendo 64'), isFalse);
    expect(fields.console(null), isFalse);
    expect(FieldQuery('console:ps').console('PS2'), isTrue);
    expect(FieldQuery('console:playstation').console('PS2'), isFalse);
    expect(FieldQuery('console:gba').console('Windows, GBA'), isTrue);
    expect(FieldQuery('console:').console(null), isTrue);

    Track rip(String? console) => Track(id: 'k:$console', title: 'Theme', artist: 'x', origin: TrackOrigin.khinsider, gameRipPlatform: console);
    final matches = trackMatcher('theme console:snes');
    expect([matches(rip('snes')), matches(rip('n64')), matches(rip(null))], [true, false, false]);
  });

  test('a soundtrack’s songs match every console it is for, and keep them', () {
    final t = Track(id: 'k', title: 'Theme', artist: 'x', origin: TrackOrigin.khinsider, consoles: 'SNES, PlayStation');
    for (final asked in ['snes', 'ps1']) {
      expect(FieldQuery('console:$asked').track(Track.fromJson(t.toJson())), isTrue);
    }
    expect(FieldQuery('console:n64').track(t), isFalse);
    expect(t.copyWith(title: 'Other').consoles, 'SNES, PlayStation');
  });

  test('genre: takes words in quotes, and works for albums, artists and Search', () {
    expect(genre('genre:"hip hop"'), ['Hippy']);
    final fields = FieldQuery('poppy genre:"hip hop"');
    // The sources are asked for the words alone.
    expect(fields.plain, 'poppy');
    expect(fields.isEmpty, isFalse);
    expect(fields.track(genred[2]), isTrue);
    expect(fields.track(genred[0]), isFalse);
    expect(FieldQuery('genre:').isEmpty, isTrue);
  });
}
