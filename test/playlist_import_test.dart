import 'package:arion/services/playlist_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('knows which links it can import', () {
    expect(PlaylistImport.isImportLink('https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc'), isTrue);
    expect(PlaylistImport.isImportLink('https://open.spotify.com/intl-de/album/4aawyAB9vmqN3uQ7FjRGTy'), isTrue);
    expect(PlaylistImport.isImportLink('https://www.deezer.com/en/playlist/908622995'), isTrue);
    expect(PlaylistImport.isImportLink('https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb'), isTrue);
    expect(PlaylistImport.isImportLink('https://open.spotify.com/track/abc'), isFalse);
    expect(PlaylistImport.isImportLink('https://example.com/playlist/1'), isFalse);
    expect(PlaylistImport.isImportLink('daft punk'), isFalse);
  });

  test('reads an Exportify CSV with quotes and several artists', () {
    const csv = '﻿"Track URI","Track Name","Album Name","Artist Name(s)","Duration (ms)"\n'
        '"spotify:track:1","One More Time","Discovery","Daft Punk","320000"\n'
        '"spotify:track:2","Hello, World ""Live""","X","A;B","1000"\n';
    final l = PlaylistImport.fromFile(csv, name: 'x');
    expect(l.songs.map((s) => s.toString()), ['Daft Punk - One More Time', 'A, B - Hello, World "Live"']);
  });

  test('reads semicolon CSVs and Spotify JSON exports', () {
    final a = PlaylistImport.fromFile('title;artist\nSong;Band\n');
    expect(a.songs.single.title, 'Song');
    final b = PlaylistImport.fromFile('{"tracks":[{"artist":"Band","album":"A","track":"Song","uri":"u"}]}');
    expect(b.songs.single.artist, 'Band');
  });

  test('a file without title and artist columns is refused', () {
    expect(() => PlaylistImport.fromFile('a,b\n1,2\n'), throwsA(isA<ImportException>()));
  });
}
