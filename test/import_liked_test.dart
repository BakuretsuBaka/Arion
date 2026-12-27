import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String id, {String title = 'Echo', String artist = 'Nova', String album = 'Sky', int seconds = 200, TrackOrigin origin = TrackOrigin.saavn}) =>
    Track(id: id, title: title, artist: artist, album: album, origin: origin, uri: 'https://example.invalid/$id.mp3', duration: Duration(seconds: seconds));

void main() {
  late Directory dir;
  late UserLibrary user;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion_import_liked');
    user = await UserLibrary.load(directory: dir);
    user.likeAll([song('mine')], at: {'mine': DateTime(2020)});
  });
  tearDown(() async {
    await user.flush();
    user.dispose();
    await dir.delete(recursive: true);
  });

  test('a liked song found again as another copy is not liked twice', () {
    final added = user.likeImported([
      song('mine'),
      // Its album page's entry, then another source's under another album.
      song('page', artist: 'Nova, Guest'),
      song('other', album: 'Greatest Hits', seconds: 202, origin: TrackOrigin.musify),
    ]);
    expect(added, 0);
    expect(user.likedIds, ['mine']);
    expect(user.likedAt(song('mine')), DateTime(2020));
  });

  test('other songs and other cuts are still added', () {
    final added = user.likeImported([
      song('live', title: 'Echo (Live)', album: 'On Stage'),
      song('long', album: 'Extended', seconds: 320),
      song('cover', artist: 'Another Band', album: 'Covers'),
    ]);
    expect(added, 3);
  });
}
