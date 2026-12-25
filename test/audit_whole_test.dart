import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/playlist_file.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Directory tmp() => Directory.systemTemp.createTempSync('arion_audit');
Track song(String id, {String artist = 'Band', String album = 'Record', String title = 'Song'}) =>
    Track(id: id, title: title, artist: artist, album: album, origin: TrackOrigin.saavn, uri: 'https://x.invalid/$id', duration: const Duration(minutes: 3));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (_) async => tmp().path);

  test('a backup is one picture of the library, though it changes meanwhile', () async {
    final user = await UserLibrary.load(directory: tmp());
    final pl = user.createPlaylist('One', tracks: [song('saavn:1')]);
    await user.setPlaylistCover(pl, Uint8List.fromList(List.filled(100, 1)));
    final export = user.exportData();
    user.createPlaylist('Two', tracks: [song('saavn:2')]);
    final data = await export;
    expect(data['playlists'], hasLength(1));
    expect((data['tracks'] as Map).keys, ['saavn:1']);
    await user.flush();
  });

  test('in-app edits and offline choices come back from a backup', () async {
    final user = await UserLibrary.load(directory: tmp());
    final list = user.createPlaylist('Kept', tracks: [song('saavn:1')]);
    user.setOffline(list, true);
    user.editInApp('saavn:1', title: 'Mine', artist: 'Me', album: 'Own', genres: ['Jazz']);
    user.editInApp('local:/made/up/a.mp3', title: 'File', artist: 'Me', album: 'Own', genres: []);
    final data = await user.exportData();
    expect('$data', isNot(contains('/made/up')));

    final other = await UserLibrary.load(directory: tmp());
    await other.importData(data);
    expect(other.hasAppEdit('saavn:1'), isTrue);
    expect(other.hasAppEdit('local:/made/up/a.mp3'), isTrue);
    expect(other.hasAppEdit('local:/made/up/b.mp3'), isFalse);
    expect(other.isOffline(other.playlists.single), isTrue);
    await user.flush();
    await other.flush();
  });

  test('a saved album stays saved after its artist is learnt as one name', () async {
    final user = await UserLibrary.load(directory: tmp());
    final t = song('saavn:1', artist: 'Juniper & Vale', album: 'Tides');
    final saved = user.saveAlbum('Tides', [t]);
    Track.learnArtists(['Juniper & Vale']);
    expect(user.savedAlbum(UserLibrary.albumSaveKey(t))?.id, saved.id);
    await user.flush();
  });

  test('a shared playlist that would be too large goes without its picture', () {
    final cover = Uint8List(7 * 1024 * 1024);
    final long = 'x' * 1000;
    final list = PlaylistFile(name: 'Big', cover: cover, tracks: [for (var i = 0; i < 10500; i++) song('saavn:$i', title: '$i $long')]);
    final bytes = list.encode();
    expect(bytes.length, lessThanOrEqualTo(PlaylistFile.maxBytes));
  });

  test('only the plain same song may stand in for another', () {
    final wanted = song('saavn:1', artist: 'Atlas', title: 'Coming Home');
    bool fits(String artist, String title) => sameNames(wanted, song('saavn:2', artist: artist, title: title));
    expect(fits('Atlas', 'Coming Home'), isTrue);
    expect(fits('Atlas - Topic', 'Coming Home (Official Audio)'), isTrue);
    expect(fits('Guest & Atlas', 'Coming Home (feat. Guest)'), isTrue);
    expect(fits('Some Channel', 'Atlas - Coming Home'), isTrue);
    expect(fits('Atlas Ensemble', 'Coming Home'), isFalse);
    expect(fits('Atlas', 'Home Coming'), isFalse);
    expect(fits('Atlas', 'Coming Home Again'), isFalse);
  });

  test('a web page answered with 200 is not saved as a song', () async {
    final dir = tmp();
    final page = File('${dir.path}/audio.mp3')..writeAsStringSync('\n <!DOCTYPE html><p>Sign in</p>');
    final real = File('${dir.path}/real.mp3')..writeAsStringSync('ID3 made up');
    await expectLater(DownloadService.audioOnly(page), throwsA(isA<HttpException>()));
    expect(page.existsSync(), isFalse);
    expect(await DownloadService.audioOnly(real), real);
  });

  test('details, album covers and in-app edits reach your other device', () async {
    final a = await UserLibrary.load(directory: tmp()), b = await UserLibrary.load(directory: tmp());
    for (final user in [a, b]) {
      user.toggleLike(song('saavn:1', album: 'Unknown album'));
    }
    String? same(String id) => id;
    final shas = <String, String>{};
    final bytes = Uint8List.fromList(List.filled(64, 7));
    final before = b.syncState(same, shas);
    a.toggleLike(song('saavn:1', album: 'Unknown album'));
    a.toggleLike(song('saavn:1', album: 'Tides'));
    await a.setAlbumCover(['saavn:1'], bytes);
    a.editInApp('saavn:1', title: 'Mine', artist: 'Me', album: 'Own', genres: []);
    final sent = a.syncState(same, {for (final path in a.syncPictures) path: 'picture'});
    final after = {...before, ...sent};
    await b.applySync(before, after, local: same, out: same, find: (_) => null, picture: (_) async => bytes);
    expect(b.hasAppEdit('saavn:1'), isTrue);
    expect(b.syncPictures, hasLength(1));
    b.undoAppEdit('saavn:1');
    expect(b.stored('saavn:1')?.album, 'Tides');
    await a.flush();
    await b.flush();
  });
}
