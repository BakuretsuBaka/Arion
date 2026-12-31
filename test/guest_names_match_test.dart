import 'dart:io';

import 'package:arion/core/featured.dart';
import 'package:arion/core/play_queue.dart';
import 'package:arion/core/song_identity.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/deezer_catalog.dart';
import 'package:arion/services/flac_first.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/replacement.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

Track _song(String id, String title, String artist, {int? seconds = 200, String album = 'Night', TrackOrigin origin = TrackOrigin.saavn}) => Track(
    id: id, title: title, artist: artist, album: album, origin: origin, uri: 'https://x.example/$id', duration: seconds == null ? null : Duration(seconds: seconds));

Track? _own(List<Track> mine, Track t) => librarySongLookup(mine, hasFile: (_) => true, isLiked: (_) => false).ofTrack(t);

class _Strict extends OnlineSource {
  _Strict(this.song);
  final Track song;
  final asked = <String>[];
  @override
  String get id => 'strict';
  @override
  String get name => 'Strict';
  @override
  Future<List<OnlineResult>> search(String query) async {
    asked.add(query);
    // As JioSaavn does for some songs.
    if (query.contains('feat')) return const [];
    return [OnlineResult(title: song.title, subtitle: song.artist, kind: ResultKind.track, track: song)];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  tearDown(() => Track.featured = Track.producers = 'off');

  const ways = [
    ('Song', 'Ann, Bob'), ('Song', 'Ann feat. Bob'), ('Song (feat. Bob)', 'Ann'), ('Song [ft. Bob]', 'Ann'),
    ('Song (featuring Bob)', 'Ann'), ('Song (with Bob)', 'Ann'), ('Song feat. Bob', 'Ann'), ('Song feat Bob', 'Ann'), ('Song (feat. Bob)', 'Ann, Bob'),
  ];

  for (final setting in ['off', 'list', 'move']) {
    test('however a source names the guest, it is the same song ($setting)', () {
      Track.featured = Track.producers = setting;
      for (final (title, artist) in ways) {
        for (final (other, by) in ways) {
          final a = _song('a', title, artist), b = _song('b', other, by);
          final why = '$title by $artist / $other by $by';
          expect(_own([a], b), a, reason: why);
          expect(sameNames(a, b), isTrue, reason: why);
          expect(SongIdentity.keyOf(a), SongIdentity.keyOf(b), reason: why);
          expect(PlayQueue.nameKey(a), PlayQueue.nameKey(b), reason: why);
          expect(DeezerCatalog.plain(a.rawTitle), DeezerCatalog.plain(b.rawTitle), reason: why);
          expect(LyricsService.cleanTitle(title), 'Song');
          // Without the dot the name could be anything, so it scores less.
          if (other != 'Song feat Bob') expect(matchScore('$artist - $title', b, duration: a.duration), greaterThanOrEqualTo(0.9), reason: why);
        }
      }
    });

    test('other versions stay apart ($setting)', () {
      Track.featured = Track.producers = setting;
      final bob = _song('a', 'Song (feat. Bob)', 'Ann');
      final cy = _song('b', 'Song (feat. Cy)', 'Ann');
      expect(_own([bob], cy), isNull);
      expect(sameNames(bob, cy), isFalse);
      expect(_own([bob], _song('b', 'Song', 'Ann, Cy')), isNull);
      // Each names another guest, however it does.
      for (final (title, artist) in ways) {
        for (final (other, by) in [('Song', 'Ann, Cy'), ('Song (feat. Cy)', 'Ann'), ('Song feat Cy', 'Ann'), ('Ann, Cy - Song', 'Uploads')]) {
          final a = _song('a', title, artist), b = _song('b', other, by, origin: TrackOrigin.hifi);
          final why = '$title by $artist / $other by $by';
          expect(sameNames(a, b), isFalse, reason: why);
          expect(sameNames(b, a), isFalse, reason: why);
          expect(FlacFirst.sameRecording(a, [b]), isNull, reason: why);
          if (by != 'Uploads') expect(_own([a], b), isNull, reason: why);
        }
      }
      // The other way round, or by whoever uploaded it, it is the same.
      expect(sameNames(_song('a', 'Song', 'Ann, Bob'), _song('b', 'Song', 'Bob, Ann')), isTrue);
      expect(sameNames(_song('a', 'Song', 'Ann, Bob'), _song('b', 'Ann - Song', 'Some Label, Cy')), isTrue);
      expect(_own([bob], _song('b', 'Song (Remix) [feat. Bob]', 'Ann')), isNull);
      expect(_own([bob], _song('b', 'Song', 'Ann', seconds: 230)), isNull);
      // No length and no guest named: it could be the one without Bob.
      expect(_own([bob], _song('b', 'Song', 'Ann', seconds: null)), isNull);
      expect(_own([bob], _song('b', 'Song', 'Ann, Bob', seconds: null)), bob);
      // The one named just so comes first.
      final alone = _song('c', 'Song', 'Ann');
      expect(_own([bob, alone], _song('d', 'Song', 'Ann')), alone);
      expect(_own([alone, bob], _song('d', 'Song (feat. Bob)', 'Ann')), bob);
    });
  }

  test('a title to compare by', () {
    expect(bareTitle('Song (feat. Bob) [Remix]'), 'Song [Remix]');
    expect(bareTitle('Song (prod. Dee)'), 'Song');
    for (final plain in ['10 ft Tall', 'Stay (With You)', 'Gift', 'Alone With Bo']) {
      expect(bareTitle(plain), plain);
    }
    expect(sameGuests('Umbrella (feat. JAŸ-Z)', 'Ann', 'Umbrella', 'Ann, JAY-Z'), isTrue);
  });

  test('an album is one group whatever the setting', () {
    final t = _song('a', 'Song ft. Bob', 'Ann', album: 'Unknown album');
    final key = t.albumKey;
    Track.featured = 'move';
    Track.namesRevision++;
    expect(t.albumKey, key);
  });

  test('a liked song is liked on a source that names the guest elsewhere', () async {
    final dir = Directory.systemTemp.createTempSync('guests');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    user.toggleLike(_song('saavn:1', 'Song (feat. Bob)', 'Ann'));
    expect(user.isLiked(_song('hifi:1', 'Song', 'Ann, Bob', origin: TrackOrigin.hifi)), isTrue);
    // The album's version without Bob is another song.
    expect(user.isLiked(_song('hifi:2', 'Song', 'Ann', origin: TrackOrigin.hifi)), isFalse);
    await user.flush();
  });

  test('other sources are asked without the guests', () async {
    final wanted = _song('yt:1', 'Song (feat. Bob)', 'Ann');
    final source = _Strict(_song('saavn:1', 'Song', 'Ann, Bob'));
    expect((await findReplacement(wanted, [source]))?.id, 'saavn:1');
    expect((await findSong('Ann - Song (feat. Bob)', [source], duration: wanted.duration))?.id, 'saavn:1');
    expect(source.asked, ['Ann - Song', 'Ann - Song']);
    expect(await findReplacement(wanted, [_Strict(_song('saavn:1', 'Song', 'Ann, Cy'))]), isNull);
  });
}
