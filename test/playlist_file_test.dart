import 'dart:convert';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/link_shortener.dart';
import 'package:arion/services/playlist_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final song = Track(
    id: 'saavn:abc',
    title: 'Song',
    artist: 'Someone',
    album: 'Record',
    origin: TrackOrigin.saavn,
    uri: 'https://example.com/a.mp4',
  );

  test('a playlist file brings back songs, details and cover', () {
    final bytes = PlaylistFile(
      name: 'Mix',
      description: 'For you',
      by: 'Sam',
      tracks: [song],
      cover: Uint8List.fromList([1, 2, 3]),
      coverExt: 'png',
    ).encode();
    final back = PlaylistFile.decode(utf8.decode(bytes))!;
    expect((back.name, back.description, back.by, back.coverExt), ('Mix', 'For you', 'Sam', 'png'));
    expect(back.tracks.single.id, song.id);
    expect(back.cover, [1, 2, 3]);
  });

  test('other files are not playlist files, bad covers are dropped', () {
    expect(PlaylistFile.decode('title,artist\nA,B'), isNull);
    expect(PlaylistFile.decode('{"tracks": []}'), isNull);
    final j = {'arion': 'playlist', 'name': 'X', 'tracks': [], 'cover': {'type': '../sh', 'data': 'AAAA'}};
    expect(PlaylistFile.decode(jsonEncode(j))!.cover, isNull);
  });

  test('the file name is safe', () {
    expect(PlaylistFile.fileName('a/b:c?'), 'abc.arion.json');
    expect(PlaylistFile.fileName('..'), 'playlist.arion.json');
  });

  test('only spoo.me short links are taken', () async {
    expect(LinkShortener.parse('{"short_url":"https://spoo.me/Ab3_x"}'), 'https://spoo.me/Ab3_x');
    expect(LinkShortener.parse('{"short_url":"https://evil.example/x"}'), isNull);
    expect(LinkShortener.parse('<html>'), isNull);
    expect(LinkShortener.find('look: https://spoo.me/Ab3_x !'), 'https://spoo.me/Ab3_x');
    expect(LinkShortener.find('https://spoo.me.evil.example/x'), isNull);
    expect(await LinkShortener.shorten('https://example.com/#${'a' * 9000}'), isNull);
  });
}
