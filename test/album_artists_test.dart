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

  test('a compilation isn’t by the artist of the song it was opened from', () {
    final songs = by(['A', 'B, X', 'C', 'D', 'E']);
    expect(isCompilation(songs), isTrue);
    expect(isGuestOf('B, X', songs), isTrue);
    expect(isGuestOf('2019', songs), isFalse);
    expect(isGuestOf('Various Artists', songs), isFalse);
    // A producer on every song is who it is by, though others lead them.
    expect(isGuestOf('P', by(['A, P', 'B, P', 'C, P', 'D, P'])), isFalse);
    expect(isCompilation(by(['A', 'A', 'B'])), isFalse);
  });
}
