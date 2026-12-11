import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String title) => Track(
  id: 'saavn:$title', title: title, artist: 'Quartz & Reed', album: 'Glass', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$title',
);

void main() {
  test('every song of an album gets the same key, whenever it was first looked at', () {
    final name = 'quartz & reed';
    Track.wholeArtistNames.remove(name);
    addTearDown(() => Track.wholeArtistNames.remove(name));
    final before = song('One'), after = song('Two');
    final early = before.albumKey;
    Track.learnArtists(['Quartz & Reed']);
    expect(after.albumKey, before.albumKey);
    expect(before.albumKey, isNot(early));
  });

  test('lyrics are looked up under the whole name of a band', () {
    expect(Track.primaryArtist('Simon & Garfunkel'), 'Simon & Garfunkel');
    expect(Track.primaryArtist('Earth, Wind & Fire'), 'Earth, Wind & Fire');
    expect(LyricsService.cleanTitle('Song (feat. Someone)'), 'Song');
  });
}
