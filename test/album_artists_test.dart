import 'package:arion/core/album_artists.dart';
import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<Track> by(List<String> artists) => [
    for (final (i, a) in artists.indexed) Track(id: '$i', title: '$i', artist: a, album: 'x', origin: TrackOrigin.musify),
  ];

  test('an album says who it is by', () {
    expect(albumArtists(by(['A', 'A, B', 'A feat. C'])), 'A');
    expect(albumArtists(by(['B', 'A', 'A', 'B'])), 'B, A');
    expect(albumArtists(by(['A', 'B', 'C', 'D', 'E'])), isNull);
    expect(albumArtists(by(['Unknown artist'])), isNull);
  });
}
