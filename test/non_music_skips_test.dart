import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/non_music_skips.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track yt(String id, {int seconds = 200}) =>
      Track(id: 'yt:$id', title: 'Song', artist: 'Band', origin: TrackOrigin.youtube, uri: 'x', duration: Duration(seconds: seconds));

  String answer(String id, List<Map<String, Object?>> segs) => jsonEncode([
        {'videoID': 'other00000x', 'segments': <Object>[]},
        {'videoID': id, 'segments': segs},
      ]);
  Map<String, Object?> seg(double a, double b, int votes, {int locked = 0, double length = 200, String category = 'music_offtopic'}) =>
      {'segment': [a, b], 'category': category, 'actionType': 'skip', 'votes': votes, 'locked': locked, 'videoDuration': length};

  test('asks with a short hash, keeps voted-up and locked parts, and unrated ones only when allowed', () async {
    final dir = Directory.systemTemp.createTempSync('nm');
    addTearDown(() => dir.deleteSync(recursive: true));
    Uri? asked;
    var calls = 0;
    final skips = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async {
      asked = u;
      calls++;
      return answer('abcdefghijk', [seg(0, 20, 5), seg(100, 110, 0), seg(120, 130, 0, locked: 1), seg(150, 160, -1, locked: 0), seg(170, 170.5, 3), seg(180, 190, 3, category: 'sponsor')]);
    });
    final prefix = sha256.convert(utf8.encode('abcdefghijk')).toString().substring(0, 5);
    final found = await skips.segments(yt('abcdefghijk'));
    expect(asked!.path, '/api/skipSegments/$prefix');
    expect(asked!.queryParameters['categories'], '["music_offtopic"]');
    expect([for (final s in found) (s.start.inSeconds, s.end.inSeconds)], [(0, 20), (120, 130)]);

    skips.unrated = true;
    expect([for (final s in await skips.segments(yt('abcdefghijk'))) s.start.inSeconds], [0, 100, 120]);
    expect(calls, 1, reason: 'the answer is kept');

    // Kept on disk too.
    await skips.idle;
    final again = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async => fail('asked again'));
    await again.load();
    expect((await again.segments(yt('abcdefghijk'))).length, 2);
  });

  test('ignores songs that are not YouTube videos, a failing service, and segments for a different length', () async {
    final dir = Directory.systemTemp.createTempSync('nm');
    addTearDown(() => dir.deleteSync(recursive: true));
    final skips = NonMusicSkips(File('${dir.path}/s.json'), get: (u) async => answer('abcdefghijk', [seg(0, 20, 5, length: 300)]));
    expect(await skips.segments(Track(id: 'local:/a.mp3', title: 'a', artist: 'b', origin: TrackOrigin.local, uri: '/a.mp3')), isEmpty);
    expect(await skips.segments(yt('abcdefghijk', seconds: 200)), isEmpty);
    expect((await skips.segments(yt('abcdefghijk', seconds: 301))).length, 1);

    final broken = NonMusicSkips(File('${dir.path}/b.json'), get: (u) async => throw const SocketException('down'));
    expect(await broken.segments(yt('abcdefghijk')), isEmpty);
    final offline = NonMusicSkips(File('${dir.path}/c.json'), get: (u) async => null);
    expect(await offline.segments(yt('abcdefghijk')), isEmpty);
  });
}
