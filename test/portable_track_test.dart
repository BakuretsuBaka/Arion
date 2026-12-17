import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/playlist_file.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const page = 'https://music.youtube.com/watch?v=abc';
  Track youtube() => Track(id: 'yt:abc', title: 'Video', artist: 'A', origin: TrackOrigin.youtube, uri: 'ytdlp:$page', pageUrl: page);
  Track saavn() => Track(id: 'saavn:1', title: 'Song', artist: 'B', origin: TrackOrigin.saavn, uri: 'https://audio.example.invalid/1.mp4');

  test('downloaded songs are shared by their web address, never by their file', () async {
    final dir = Directory.systemTemp.createTempSync('arion-portable');
    addTearDown(() => dir.deleteSync(recursive: true));
    final files = [for (final n in ['a', 'b']) File('${dir.path}/$n.m4a')..writeAsStringSync('x')];
    File('${dir.path}/library.json').writeAsStringSync(jsonEncode({
      'tracks': {for (final t in [youtube(), saavn()]) t.id: t.toJson()},
      'downloads': {'yt:abc': files[0].path, 'saavn:1': files[1].path},
      'playlists': [
        {'id': 'p', 'name': 'Mix', 'created': 1, 'tracks': ['yt:abc', 'saavn:1']},
      ],
    }));
    final user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    // As the playlist page hands them over: playing from the downloads.
    final shown = [for (final t in [youtube(), saavn()]) user.resolve(t)];
    expect(shown.map((t) => t.uri), files.map((f) => f.path));

    final shared = [for (final t in shown) user.forSharing(t)];
    final link = PlaylistCode.encode('Mix', shared);
    final file = utf8.decode(PlaylistFile(name: 'Mix', tracks: shared).encode());
    final backup = jsonEncode(await user.exportData());
    final opened = PlaylistCode.decode(link)!.tracks;
    expect(opened.map((t) => t.uri), ['ytdlp:$page', 'https://audio.example.invalid/1.mp4']);
    for (final out in [file, backup, jsonEncode([for (final t in opened) t.toJson()])]) {
      expect(out, isNot(contains(dir.path)));
    }

    // Even a song only known by its file never names it.
    final alone = PlaylistCode.decode(PlaylistCode.encode('Mix', shown))!.tracks;
    expect(alone.map((t) => t.uri), ['ytdlp:$page', null]);
  });

  test('file paths of every system are left out', () {
    for (final path in ['/Users/someone/a.m4a', r'C:\Users\someone\a.m4a', r'\\server\music\a.m4a', 'file:///a.m4a', 'content://media/1']) {
      expect(saavn().copyWith(uri: path, path: path).toPortableJson().containsKey('uri'), isFalse, reason: path);
    }
    expect(saavn().toPortableJson()['uri'], saavn().uri);
  });

  test('tags changed only inside Arion show, are kept, and can be undone', () async {
    final dir = Directory.systemTemp.createTempSync('arion-app-edits');
    addTearDown(() => dir.deleteSync(recursive: true));
    final song = Track(id: 'local:/music/a.ogg', title: 'File title', artist: 'File artist', album: 'File album', origin: TrackOrigin.local, uri: '/music/a.ogg', path: '/music/a.ogg', genres: const ['Rock']);
    var user = await UserLibrary.load(directory: dir);
    user.editInApp(song.id, title: 'New', artist: 'Someone', album: 'Record', genres: ['Pop', 'Jazz']);
    final shown = user.resolveForDisplay(song);
    expect((shown.title, shown.artist, shown.album), ('New', 'Someone', 'Record'));
    expect(shown.genres, ['Pop', 'Jazz']);
    expect(user.resolve(song).title, 'New');
    await user.flush();
    user.dispose();

    user = await UserLibrary.load(directory: dir);
    addTearDown(user.dispose);
    expect(user.hasAppEdit(song.id), isTrue);
    expect(user.resolveForDisplay(song).genres, ['Pop', 'Jazz']);
    user.undoAppEdit(song.id);
    expect(user.hasAppEdit(song.id), isFalse);
    expect(user.resolveForDisplay(song).title, 'File title');
    expect(user.resolveForDisplay(song).genres, ['Rock']);
  });
}
