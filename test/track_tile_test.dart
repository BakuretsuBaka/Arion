import 'package:arion/core/track.dart';
import 'package:arion/ui/widgets/track_tile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track t({String album = 'Born To Die', String title = 'Off To The Races', TrackOrigin o = TrackOrigin.saavn}) =>
      Track(id: 'x', title: title, artist: 'Lana Del Rey', album: album, origin: o);

  test('artist, album, source', () {
    expect(TrackTile.subtitleFor(t()), 'Lana Del Rey • Born To Die • Saavn');
  });
  test('album left out when it says nothing', () {
    expect(TrackTile.subtitleFor(t(album: 'Unknown album')), 'Lana Del Rey • Saavn');
    expect(TrackTile.subtitleFor(t(album: 'Off To The Races')), 'Lana Del Rey • Saavn');
    expect(TrackTile.subtitleFor(t(), showAlbum: false), 'Lana Del Rey • Saavn');
  });
}
