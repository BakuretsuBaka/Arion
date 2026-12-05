import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cover and description survive saving', () {
    final pl = Playlist(id: 'pl_1', name: 'Gym', created: DateTime(2026), trackIds: ['a'], cover: '/x/c.jpg', description: 'loud');
    final back = Playlist.fromJson(pl.toJson());
    expect(back.cover, '/x/c.jpg');
    expect(back.description, 'loud');
    expect(back.trackIds, ['a']);
  });
  test('old playlists without them still load', () {
    final back = Playlist.fromJson({'id': 'p', 'name': 'Old', 'created': 0, 'tracks': []});
    expect(back.cover, isNull);
    expect(back.description, isNull);
  });
  test('a saved album or playlist remembers what it was saved from', () {
    final a = Playlist(id: 'al_1', name: 'GTA VI', created: DateTime(2026), savedFrom: 'album:gtavi|various');
    expect(Playlist.fromJson(a.toJson()).savedFrom, 'album:gtavi|various');
  });
}
