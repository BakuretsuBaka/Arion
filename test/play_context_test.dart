import 'package:arion/core/play_context.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
