import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String id, {String title = 'Oblivion', int seconds = 251, String album = 'Visions'}) => Track(
  id: id, title: title, artist: 'Grimes', album: album, origin: TrackOrigin.youtube, uri: 'ytdlp:$id', duration: Duration(seconds: seconds),
);

void main() {
  test('the same song on its album page shows as liked, and unliking takes both', () async {
    final user = await UserLibrary.load(directory: Directory.systemTemp.createTempSync('arion_like'));
    final liked = song('yt:video'), onAlbum = song('yt:album', seconds: 252);
    user.like(liked);
    expect(user.isLiked(onAlbum), isTrue);
    expect(user.isLiked(song('yt:other', title: 'Genesis')), isFalse);
    expect(user.isLiked(song('yt:live', seconds: 300)), isFalse);
    expect(user.isLiked(song('yt:x', album: 'Art Angels')), isFalse);
    user.toggleLike(onAlbum);
    expect(user.isLiked(liked), isFalse);
    expect(user.isLiked(onAlbum), isFalse);
    user.toggleLike(onAlbum);
    expect(user.isLiked(onAlbum), isTrue);
    await user.flush();
  });
}
