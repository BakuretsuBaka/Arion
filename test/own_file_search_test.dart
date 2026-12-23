import 'package:arion/core/track.dart';
import 'dart:io';

import 'package:arion/services/sharing.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track song(String id, String title, int? seconds, {TrackOrigin origin = TrackOrigin.youtube}) => Track(
        id: id,
        title: title,
        artist: 'Band',
        origin: origin,
        uri: id,
        duration: seconds == null ? null : Duration(seconds: seconds),
      );

  test('a result you have as a file is that file, once', () {
    final own = song('mine', 'Song', 200, origin: TrackOrigin.local);
    final lookup = librarySongLookup([own], hasFile: (_) => true, isLiked: (_) => false);
    final results = preferOwnFiles([
      song('a', 'Song', 202),
      song('b', 'Song', 201, origin: TrackOrigin.saavn),
      song('c', 'Song', 230),
      song('d', 'Song (Live)', 200),
      song('e', 'Song', null),
    ], lookup);
    expect([for (final t in results) t.id], ['mine', 'c', 'd', 'e']);
  });

  test('your file keeps the link of the song it was matched with', () async {
    final folder = await Directory.systemTemp.createTemp('arion-own-link');
    addTearDown(() => folder.delete(recursive: true));
    final file = folder;
    final own = song('mine', 'Song', 200, origin: TrackOrigin.local);
    final user = await UserLibrary.load(directory: file);
    expect(songLink(own, user), isNull);
    user.noteOwnLink('mine', 'https://example.com/song');
    user.noteOwnLink('mine', 'https://example.com/other');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(songLink(own, await UserLibrary.load(directory: file)), 'https://example.com/song');
  });
}
