import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track song(String title, String album, {String artist = 'Paper Ferries'}) =>
      Track(id: 'saavn:1', title: title, artist: artist, album: album, origin: TrackOrigin.saavn);

  test('a single’s album is cleaned up like its title; other albums keep their names', () {
    addTearDown(() => Track.featured = 'off');
    final single = song('Lanterns (feat. Night Owl)', 'Paper Ferries - Lanterns (feat. Night Owl)');
    expect(single.shownAlbum, 'Lanterns (feat. Night Owl)');
    Track.featured = 'move';
    expect(single.title, 'Lanterns');
    expect(single.shownAlbum, 'Lanterns');
    expect(song('Lanterns (feat. Night Owl)', 'Lanterns (feat. Night Owl)').shownAlbum, 'Lanterns');
    // What is saved stays as the source has it.
    expect(single.album, 'Paper Ferries - Lanterns (feat. Night Owl)');
    // An album that isn't the song's own single.
    expect(song('Lanterns', 'Paper Ferries - Harbour Lights').shownAlbum, 'Paper Ferries - Harbour Lights');
    expect(song('Tide', 'Harbour (feat. Night Owl)').shownAlbum, 'Harbour (feat. Night Owl)');
    expect(song('Lanterns', 'Unknown album').shownAlbum, 'Unknown album');
  });
}
