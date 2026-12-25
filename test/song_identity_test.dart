import 'dart:io';

import 'package:arion/core/song_identity.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/listening_history.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String id, String title, String artist, int seconds, {TrackOrigin origin = TrackOrigin.saavn}) =>
    Track(id: id, title: title, artist: artist, album: 'Rec', origin: origin, uri: 'https://x.invalid/$id', duration: Duration(seconds: seconds));

void main() {
  group('which copies are one song', () {
    test('the same song on two sources', () {
      final same = SongIdentity.merge([song('saavn:1', 'Fine Song', 'The Band', 200), song('yt:1', 'Fine Song', 'The Band', 201, origin: TrackOrigin.youtube)], {});
      expect(same, {'yt:1': 'saavn:1'});
    });

    test('spelling, featured artists and labels do not matter', () {
      final copies = [
        song('a', 'Fine Song', 'The Band', 200),
        song('b', 'FINE SONG (Official Audio)', 'the band', 200),
        song('c', 'Fine Song (feat. Someone)', 'The Band, Someone', 200),
        song('d', 'Fine Song feat. Someone Else', 'The Band feat. X', 200),
      ];
      expect(SongIdentity.merge(copies, {}).length, 3);
    });

    test('a version, another artist or another length is another song', () {
      final copies = [
        song('studio', 'Fine Song', 'The Band', 200),
        song('live', 'Fine Song (Live)', 'The Band', 200),
        song('remix', 'Fine Song - Remix', 'The Band', 200),
        song('cover', 'Fine Song', 'Other Band', 200),
        song('long', 'Fine Song', 'The Band', 215),
      ];
      expect(SongIdentity.merge(copies, {}), isEmpty);
    });

    test('without a length, an artist or a title it cannot be told', () {
      final bare = Track(id: 'x', title: 'Fine Song', artist: 'The Band', album: 'Rec', origin: TrackOrigin.link, uri: 'https://x.invalid/x.mp3');
      expect(SongIdentity.merge([song('a', 'Fine Song', 'The Band', 200), bare], {}), isEmpty);
      expect(SongIdentity.keyOf(song('a', 'Fine Song', 'Unknown artist', 200)), isNull);
      expect(SongIdentity.keyOf(song('a', '', 'The Band', 200)), isNull);
      expect(SongIdentity.keyOf(song('r', 'Fine Song', 'The Band', 200, origin: TrackOrigin.radio)), isNull);
    });

    test('the most played copy stands for the others', () {
      final copies = [song('a', 'Fine Song', 'The Band', 200), song('b', 'Fine Song', 'The Band', 200), song('c', 'Fine Song', 'The Band', 201)];
      expect(SongIdentity.merge(copies, {'a': 1, 'b': 5, 'c': 2}), {'a': 'b', 'c': 'b'});
      // Equal: the lower id, always the same one.
      expect(SongIdentity.merge(copies, {}), {'b': 'a', 'c': 'a'});
    });
  });

  group('plays are counted together', () {
    late Directory dir;
    late ListeningHistory history;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('arion_identity');
      history = await ListeningHistory.load(File('${dir.path}/h.json'));
    });
    tearDown(() async {
      // A save still being written would fill the folder again while it goes.
      await history.flush();
      history.dispose();
      await dir.delete(recursive: true);
    });

    test('in the yearly recap', () {
      final now = DateTime.now();
      final year = now.year;
      var n = 0;
      DateTime at() => DateTime(year, 3, 1, 12, n++);
      final saavn = song('saavn:1', 'Fine Song', 'The Band', 200);
      final yt = song('yt:1', 'Fine Song', 'The Band', 200, origin: TrackOrigin.youtube);
      final other = song('saavn:2', 'Other Song', 'Another', 180);
      for (var i = 0; i < 2; i++) {
        history.record(saavn, at());
      }
      for (var i = 0; i < 3; i++) {
        history.record(yt, at());
      }
      for (var i = 0; i < 4; i++) {
        history.record(other, at());
      }
      final recap = history.recap(year)!;
      expect(recap.songs, 2);
      expect((recap.topSongs.first.track.id, recap.topSongs.first.plays), ('yt:1', 5));
      expect(recap.topSongs[1].plays, 4);
      expect(recap.plays, 9);
    });
  });
}
