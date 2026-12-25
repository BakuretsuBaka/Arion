import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String artist) => Track(id: 'yt:$artist', title: 'x', artist: artist, origin: TrackOrigin.youtube);

void main() {
  test('a song a blocked artist is on in any way is blocked, and it is kept', () async {
    final folder = await Directory.systemTemp.createTemp('arion_block');
    addTearDown(() => folder.delete(recursive: true));
    final user = await UserLibrary.load(directory: folder);
    user.setBlocked('Paper Ferries', true);
    expect(user.isBlocked('paper ferries '), isTrue);
    expect(user.blocks(song('Paper Ferries')), isTrue);
    expect(user.blocks(song('Paper Ferries, Lamp Post')), isTrue);
    expect(user.blocks(song('Lamp Post, Paper Ferries')), isTrue);
    expect(user.blocks(Track(id: 'yt:f', title: 'Tide (feat. Paper Ferries)', artist: 'Lamp Post', origin: TrackOrigin.youtube)), isTrue);
    expect(user.blocks(song('Lamp Post')), isFalse);
    expect(user.blocks(song('Paper Ferries Club')), isFalse);
    await user.flush();
    final again = await UserLibrary.load(directory: folder);
    expect(again.isBlocked('Paper Ferries'), isTrue);
    again.setBlocked('Paper Ferries', false);
    expect(again.blocks(song('Paper Ferries')), isFalse);
  });

  test('a Bandcamp shop is offered only where the page links one', () {
    const page = 'https://ferries.bandcamp.com';
    expect(BandcampSource.merchPage('<a href="/merch">merch</a>', page), '$page/merch');
    expect(BandcampSource.merchPage('<a href="/music">music</a>', page), isNull);
  });
}
