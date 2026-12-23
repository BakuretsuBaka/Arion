import 'package:arion/core/featured.dart';
import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => Track.featured = Track.producers = 'off');

  test('guests named in a title, each once and only if not credited yet', () {
    void gives(String title, String artist, String clean, List<String> guests) {
      final found = featuredIn(title, artist);
      expect(found.title, clean, reason: title);
      expect(found.guests, guests, reason: title);
    }

    gives('Song (feat. Ann Other & Bo)', 'Cy', 'Song', ['Ann Other', 'Bo']);
    gives('Song (feat. Bo) (feat. Bo)', 'Cy', 'Song', ['Bo']);
    gives('Song (feat. Bo)', 'Cy, Bo', 'Song', []);
    gives('Song ft. Bo (Remix)', 'Cy', 'Song (Remix)', ['Bo']);
    gives('BOTH (with 21 Savage)', 'Cy, Bia', 'BOTH', ['21 Savage']);
    for (final plain in ['10 ft Tall', 'Alone With Bo', 'Stay (With You)', 'Song (with Orchestra)', 'Song (Bo Remix)', 'Soft. Touch', 'A Song Featuring Nobody']) {
      expect(featuredIn(plain, 'Cy').title, plain);
    }
  });

  test('the setting changes what is shown, never what is kept', () {
    final t = Track(id: 'a', title: 'Song (feat. Bo)', artist: 'Cy', origin: TrackOrigin.local);
    expect((t.title, t.artist, t.credit), ('Song (feat. Bo)', 'Cy', 'Cy'));
    Track.featured = 'list';
    expect((t.title, t.artist, t.credit), ('Song (feat. Bo)', 'Cy', 'Cy, Bo'));
    Track.featured = 'move';
    expect((t.title, t.artist, t.credit), ('Song', 'Cy, Bo', 'Cy, Bo'));
    expect((t.toJson()['title'], t.toJson()['artist']), ('Song (feat. Bo)', 'Cy'));
    expect(t.copyWith(album: 'x').rawTitle, 'Song (feat. Bo)');
    // Nobody to add them to: the title stays.
    final unknown = Track(id: 'b', title: 'Song (feat. Bo)', origin: TrackOrigin.local);
    expect(unknown.title, 'Song (feat. Bo)');
    Track.featured = 'off';
    expect((t.title, t.artist), ('Song (feat. Bo)', 'Cy'));
  });

  test('producers have a setting of their own', () {
    final t = Track(id: 'a', title: 'Pegasus (feat. Bo) (prod. WILLIE G)', artist: 'Cy', origin: TrackOrigin.saavn);
    Track.featured = 'move';
    expect((t.title, t.artist), ('Pegasus (prod. WILLIE G)', 'Cy, Bo'));
    Track.producers = 'list';
    expect((t.title, t.artist, t.credit), ('Pegasus (prod. WILLIE G)', 'Cy, Bo', 'Cy, Bo, WILLIE G'));
    Track.producers = 'move';
    expect((t.title, t.artist), ('Pegasus', 'Cy, Bo, WILLIE G'));
    Track.featured = 'off';
    expect((t.title, t.artist), ('Pegasus (feat. Bo)', 'Cy, WILLIE G'));
    for (final (title, clean) in [('Song [Prod by Dee]', 'Song'), ('Song (produced by Dee)', 'Song'), ('Song prod. Dee', 'Song'), ('Prodigy', 'Prodigy'), ('Song (Product Mix)', 'Song (Product Mix)')]) {
      expect(producersIn(title, 'Cy').title, clean, reason: title);
    }
  });

  test('radio stations and podcast episodes are left alone', () {
    Track.featured = 'move';
    for (final origin in [TrackOrigin.radio, TrackOrigin.podcast]) {
      final t = Track(id: origin.name, title: 'Episode 5 (with John Smith)', artist: 'The Show', origin: origin);
      expect((t.title, t.artist), ('Episode 5 (with John Smith)', 'The Show'));
    }
  });
}
