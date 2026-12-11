import 'package:arion/services/playlist_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  likedSongsTests();
  test('reads song lengths', () {
    expect(PlaylistImport.parseLength('3:20'), const Duration(seconds: 200));
    expect(PlaylistImport.parseLength('1:02:03'), const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(PlaylistImport.parseLength('200'), const Duration(seconds: 200));
    expect(PlaylistImport.parseLength('200000'), const Duration(seconds: 200));
    expect(PlaylistImport.parseLength('1000', inMs: true), const Duration(seconds: 1));
    expect(PlaylistImport.parseLength(''), isNull);
    expect(PlaylistImport.parseLength('soon'), isNull);
    final l = PlaylistImport.fromFile('"Track Name","Artist Name(s)","Duration (ms)"\n"A","B","320000"\n');
    expect(l.songs.single.duration, const Duration(seconds: 320));
    final j = PlaylistImport.fromFile('{"tracks":[{"artist":"Band","track":"Song","duration_ms":215000}]}');
    expect(j.songs.single.duration, const Duration(seconds: 215));
  });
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

void likedSongsTests() {
  test('saved-songs files go to Liked Songs, playlists stay playlists', () {
    for (final n in ['liked songs', 'Liked Songs', 'liked_songs', 'YourLibrary', 'Saved tracks', 'Lieblingssongs']) {
      expect(PlaylistImport.looksLikeLikedSongs(n), isTrue, reason: n);
    }
    for (final n in ['anabolic', 'My liked playlist', 'Road trip', 'Favorite Jazz.csv', 'Saved Road Trip', 'liked songs 2020 mix', 'Imported playlist']) {
      expect(PlaylistImport.looksLikeLikedSongs(n), isFalse, reason: n);
    }
    final l = PlaylistImport.fromFile('Track Name,Artist Name(s),Added At\nA,B,2020-01-02T03:04:05Z\n', name: 'liked songs');
    expect(l.liked, isTrue);
    expect(l.songs.single.addedAt, DateTime.utc(2020, 1, 2, 3, 4, 5));
    expect(PlaylistImport.fromFile('Track Name,Artist Name(s)\nA,B\n', name: 'Favorite Jazz.csv').liked, isFalse);
  });

  test('a field that says milliseconds is milliseconds, and a bad number costs only itself', () {
    final l = PlaylistImport.fromFile(
      '{"tracks":[{"artist":"A","track":"Interlude","duration_ms":3000},'
      '{"artist":"A","track":"Plain","duration":200},{"artist":"A","track":"After"}]}',
    );
    expect([for (final s in l.songs) s.duration], [const Duration(seconds: 3), const Duration(seconds: 200), null]);
    expect(PlaylistImport.parseLength('NaN'), isNull);
    expect(PlaylistImport.parseLength('Infinity'), isNull);
    final csv = PlaylistImport.fromFile('"Track Name","Artist Name(s)","Duration"\n"A","B","NaN"\n"C","D","3:00"\n');
    expect([for (final s in csv.songs) s.duration], [null, const Duration(minutes: 3)]);
  });
}
