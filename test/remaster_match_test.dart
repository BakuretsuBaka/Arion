import 'dart:async';

import 'package:arion/core/track.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

Track _track(String title) => Track(id: 'saavn:$title', title: title, artist: 'The Night Ferries', origin: TrackOrigin.saavn, uri: 'https://example.com/a');

class _Source implements OnlineSource {
  _Source(this.answer);
  final Future<List<OnlineResult>> Function() answer;
  @override
  Future<List<OnlineResult>> search(String query) => answer();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a remaster label at the end does not count against a match', () {
    for (final asked in ['Paper Lanterns - 2009 Remaster', 'Paper Lanterns - Remastered 2011', 'Paper Lanterns - Remastered']) {
      for (final found in ['Paper Lanterns', 'Paper Lanterns (2009 Remaster)', 'Paper Lanterns - 2012 Remaster']) {
        expect(matchScore('The Night Ferries - $asked', _track(found)), greaterThanOrEqualTo(0.9), reason: '$asked / $found');
      }
    }
    // Another version still is one.
    expect(matchScore('The Night Ferries - Paper Lanterns - 2009 Remaster', _track('Paper Lanterns (Live)')), lessThan(0.9));
  });

  test('a slow source does not lose what an earlier one had', () async {
    final close = _Source(() async => [OnlineResult(title: 'x', subtitle: '', kind: ResultKind.track, track: _track('Paper Lanterns at Night'))]);
    final stuck = _Source(() => Completer<List<OnlineResult>>().future);
    final found = await findSong('The Night Ferries - Paper Lanterns', [close, stuck, stuck], within: const Duration(milliseconds: 200));
    expect(found?.title, 'Paper Lanterns at Night');
  });
}
