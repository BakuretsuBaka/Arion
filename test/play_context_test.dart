import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/links.dart' show songsAt;
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

class _Lists extends Fake implements OnlineSource {
  @override
  String get name => 'Lists';
  @override
  Future<List<Track>> expand(OnlineResult result) async => [Track(id: result.collectionId!, title: 'x', origin: TrackOrigin.saavn)];
}

void main() {
  test('albums and playlists survive saving in Recently played', () {
    final c = PlayContext(kind: 'album', title: 'GTA VI', subtitle: 'Various', trackIds: ['a', 'b'], pageUrl: 'https://x/y');
    final back = RecentItem.fromJson(RecentItem.from(c).toJson());
    expect(back.track, isNull);
    expect(back.context!.title, 'GTA VI');
    expect(back.context!.trackIds, ['a', 'b']);
    expect(back.key, c.key);
  });
  test('the same playlist has the same key', () {
    expect(PlayContext.playlist('pl_1', 'Gym').key, PlayContext.playlist('pl_1', 'Gym (renamed)').key);
    expect(PlayContext.liked.key, 'liked');
  });

  test('only an online list too long to be kept whole is read again', () {
    expect(PlayContext.collection(title: 'Long', subtitle: '', isAlbum: false, tracks: [
      for (var i = 0; i < 500; i++) Track(id: '$i', title: '$i', origin: TrackOrigin.saavn),
    ]).trackIds.length, PlayContext.mostKept);
  });

  test('the songs of a saved online list are read by the key it was saved under', () async {
    final source = _Lists();
    expect([for (final t in await songsAt([source], 'Lists:top/50')) t.id], ['top/50']);
    expect(await songsAt([source], 'Other:1'), isEmpty);
  });
}
