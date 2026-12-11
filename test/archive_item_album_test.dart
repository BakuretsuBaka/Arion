import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String file, String artist) => Track(
    id: 'archive:the_item/$file', title: file, artist: artist, album: 'The Tape', origin: TrackOrigin.archive,
    uri: 'https://archive.org/download/the_item/$file');

void main() {
  test('an archive.org item is one album, whatever artists its songs name', () {
    expect(song('a.mp3', 'One').albumKey, song('b.mp3', 'Two ft. One').albumKey);
  });

  test('an album saved under the artist is still the saved one', () async {
    final dir = Directory.systemTemp.createTempSync('arion_archive_album');
    final first = await UserLibrary.load(directory: dir);
    final saved = first.saveAlbum('The Tape', [song('a.mp3', 'One'), song('b.mp3', 'Two')]);
    await first.flush();
    // As earlier versions wrote it.
    final file = File('${dir.path}/library.json');
    final json = jsonDecode(file.readAsStringSync()) as Map;
    (json['albums'] as List).single['savedFrom'] = 'album:the tape|one';
    file.writeAsStringSync(jsonEncode(json));

    final again = await UserLibrary.load(directory: dir);
    expect(again.savedAlbum(UserLibrary.albumSaveKey(song('a.mp3', 'One')))?.id, saved.id);
    first.dispose();
    again.dispose();
  });
}
