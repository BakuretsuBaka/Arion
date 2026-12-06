import 'package:arion/core/track.dart';
import 'package:arion/services/song_radio.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String title, String artist) =>
    Track(id: 'x:$title|$artist', title: title, artist: artist, album: 'A', origin: TrackOrigin.saavn, uri: 'x');

class Fake extends OnlineSource {
  Fake(this.tracks, {this.fail = false});
  final List<Track> tracks;
  final bool fail;
  @override
  String get id => 'fake';
  @override
  String get name => 'Fake';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.circle;
  @override
  Future<List<OnlineResult>> search(String query) async {
    if (fail) throw Exception('offline');
    return [for (final t in tracks) OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)];
  }
}

void main() {
  final seed = song('Seed', 'The Band');

  test('falls back to the artist\'s songs from other sources', () async {
    final songs = await buildSongRadio(seed, [
      Fake([song('Other', 'The Band'), song('Seed', 'The Band'), song('Nope', 'Someone Else')]),
    ]);
    expect(songs.first, seed);
    expect(songs.map((t) => t.title), containsAll(['Seed', 'Other']));
    expect(songs.any((t) => t.artist == 'Someone Else'), isFalse);
  });

  test('nothing found or offline: just the song, no error', () async {
    expect(await buildSongRadio(seed, [Fake(const [], fail: true)]), [seed]);
    expect(await buildSongRadio(seed, const []), [seed]);
    expect(await buildSongRadio(song('Seed', 'Unknown artist'), [Fake([song('Z', 'Q')])]), hasLength(1));
  });
}
