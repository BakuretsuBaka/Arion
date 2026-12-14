import 'package:arion/core/track.dart';
import 'package:arion/services/playlist_import.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String title, String artist, {String album = 'Album', Duration? length}) =>
    Track(id: '$title|$artist|$album|$length', title: title, artist: artist, album: album, origin: TrackOrigin.youtube, uri: 'x', duration: length);

void main() {
  importLookups();
  lengthTests();
  test('playlist imports use an owned copy before searching online', () async {
    const duration = Duration(minutes: 3);
    final owned = song('Night Drive', 'Artist, Guest', length: duration);
    final longer = song('Night Drive', 'Artist', length: const Duration(minutes: 4));
    final remix = song('Night Drive (Remix)', 'Artist', length: duration);
    final provider = _Source('provider', [owned]);
    final lookup = librarySongLookup(
      [longer, remix, owned],
      hasFile: (t) => t == owned,
      isLiked: (t) => t == owned,
    );
    final result = await PlaylistImport.match(
      const [ImportedSong('Night Drive', 'Artist', duration: duration)],
      [provider],
      findInLibrary: lookup,
    );
    expect(result.single, same(owned));
    expect(provider.searches, 0);
    expect(lookup('Night Drive', 'Artist', null), isNull);
    expect(lookup('Night Drive (Live)', 'Artist', duration), isNull);
  });
  test('picks the song in either order and ignores remaster tags', () {
    final right = song('Paranoid (2009 Remaster)', 'Black Sabbath');
    final list = [song('Paranoid Android', 'Radiohead'), right];
    expect(bestMatch('Black Sabbath - Paranoid', list), right);
    expect(bestMatch('Paranoid - Black Sabbath', list), right);
  });

  test('prefers the original over remixes, covers and live versions', () {
    final orig = song('One More Time', 'Daft Punk');
    final list = [
      song('One More Time (Remix)', 'Daft Punk'),
      song('One More Time', 'Some Band', album: 'Covers Vol. 2'),
      song('One More Time - Live', 'Daft Punk', album: 'Alive 2007'),
      orig,
    ];
    expect(bestMatch('Daft Punk - One More Time', list), orig);
    // Unless the station says it's the remix.
    expect(bestMatch('Daft Punk - One More Time (Remix)', list)?.title, 'One More Time (Remix)');
  });

  test('featured artists and several artists still match', () {
    final t = song('Sicko Mode', 'Travis Scott, Drake');
    expect(bestMatch('Travis Scott feat. Drake - Sicko Mode', [t]), t);
  });

  test('nothing close enough: no song', () {
    expect(bestMatch('SWR3 Morning Show - Live from Baden-Baden', [song('Morning', 'Someone')]), isNull);
    expect(bestMatch('Black Sabbath - Paranoid', [song('Iron Man', 'Black Sabbath')]), isNull);
    expect(bestMatch('Adele - Hello', [song('Hello', 'Lionel Richie')]), isNull);
  });

  test('a title without separator matches only when all words are there', () {
    final t = song('Hello', 'Adele');
    expect(bestMatch('Adele Hello', [t]), t);
    expect(bestMatch('Hello', [t]), isNull);
  });
}

class _Source extends OnlineSource {
  _Source(this.id, this.tracks, {this.fail = false});
  @override
  final String id;
  final List<Track> tracks;
  final bool fail;
  int searches = 0;
  @override
  String get name => id;
  @override
  String get description => '';
  @override
  IconData get icon => Icons.circle;
  @override
  Future<List<OnlineResult>> search(String query) async {
    searches++;
    if (fail) throw Exception('down');
    return [for (final t in tracks) OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)];
  }
}

Track _song(String source, String title, String artist) =>
    Track(id: '$source:$title', title: title, artist: artist, origin: TrackOrigin.saavn, uri: 'x');

void importLookups() {
  test('imports ask the next source only when the earlier ones miss', () async {
    final down = _Source('youtube', const [], fail: true);
    final saavn = _Source('saavn', [_song('saavn', 'Paranoid Android', 'Radiohead')]);
    final slow = _Source('soundcloud', [_song('sc', 'Paranoid Android', 'Radiohead')]);
    final hit = await findSong('Radiohead - Paranoid Android', [down, saavn, slow]);
    expect(hit?.id, 'saavn:Paranoid Android');
    expect(slow.searches, 0); // no yt-dlp process for this song

    final miss = await findSong('Radiohead - Creep', [saavn, slow]);
    expect(miss, isNull);
    expect(slow.searches, 1);
  });
}

void lengthTests() {
  test('song length nudges the score', () {
    const s = Duration(seconds: 200);
    expect(lengthAdjustment(s, const Duration(seconds: 202)), greaterThan(0));
    expect(lengthAdjustment(s, const Duration(seconds: 207)), 0);
    expect(lengthAdjustment(s, const Duration(seconds: 220)), lessThan(0));
    expect(lengthAdjustment(s, const Duration(seconds: 400)), lessThan(lengthAdjustment(s, const Duration(seconds: 220))));
    expect(lengthAdjustment(null, s), 0);
    expect(lengthAdjustment(s, null), 0);
  });

  test('the version with the right length wins', () {
    final extended = song('One More Time', 'Daft Punk', album: 'A', length: const Duration(minutes: 10));
    final single = song('One More Time', 'Daft Punk', album: 'B', length: const Duration(seconds: 320));
    expect(bestMatch('Daft Punk - One More Time', [extended, single], duration: const Duration(seconds: 321)), single);
  });

  test('a wrong length never throws away a good text match', () {
    final only = song('One More Time', 'Daft Punk', length: const Duration(minutes: 10));
    expect(bestMatch('Daft Punk - One More Time', [only], duration: const Duration(seconds: 320)), only);
  });
}
