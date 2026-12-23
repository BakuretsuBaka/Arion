import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/direct_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory folder;
  setUp(() async => folder = await Directory.systemTemp.createTemp('arion-audit'));
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await folder.delete(recursive: true);
  });

  final online = Track(id: 'saavn:1', title: 'Song', artist: 'Band', album: 'Old', origin: TrackOrigin.saavn, uri: 'https://a.invalid/1.mp4');
  final file = Track(id: '/music/song.mp3', title: 'Song', artist: 'Band', album: 'Old', origin: TrackOrigin.local, uri: '/music/song.mp3', path: '/music/song.mp3');

  test('a file that stood in for an online song is backed up and shared as that', () async {
    final user = await UserLibrary.load(directory: folder);
    final list = user.createPlaylist('Mix', tracks: [file]);
    user.like(file);
    user.noteOwnCopy(file.id, online);
    expect(user.onlineCopy(file)!.id, 'saavn:1');
    expect(PlaylistCode.decode(PlaylistCode.encode('Mix', [user.onlineCopy(file)!]))!.tracks.single.title, 'Song');
    final data = await user.exportData();
    expect((data['tracks'] as Map).keys, ['saavn:1']);
    expect((data['liked'] as Map).keys, ['saavn:1']);
    expect((data['playlists'] as List).single['tracks'], ['saavn:1']);

    // Back where the file is, it is the file again, not a second entry.
    await user.importData(data);
    expect(list.trackIds, [file.id]);

    // Elsewhere it is the online song.
    final other = await Directory.systemTemp.createTemp('arion-audit-other');
    addTearDown(() => other.delete(recursive: true));
    final there = await UserLibrary.load(directory: other);
    await there.importData(data);
    expect(there.playlists.single.trackIds, ['saavn:1']);
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('home network addresses are told from public ones', () {
    for (final host in ['localhost', 'router', 'nas.local', 'box.lan', '127.0.0.1', '0.0.0.0', '10.1.2.3', '192.168.0.1', '172.20.0.1',
      '169.254.1.1', '100.100.1.1', '::1', 'fd12:3456::1', 'fe80::1', '::ffff:192.168.0.1', '2130706433']) {
      expect(DirectLink.ownNetwork.hasMatch(Uri(scheme: 'http', host: host).host), isTrue, reason: host);
    }
    for (final host in ['example.com', 'fc.example.com', 'fdn.fr', 'archive.org', '8.8.8.8', '100.20.1.1', '172.40.0.1', '2001:4860::8888']) {
      expect(DirectLink.ownNetwork.hasMatch(Uri(scheme: 'http', host: host).host), isFalse, reason: host);
    }
  });

  test('a saved album follows its songs to their new name', () async {
    final user = await UserLibrary.load(directory: folder);
    final saved = user.saveAlbum('Old', [online]);
    final renamed = online.copyWith(album: 'New');
    user.renameSavedAlbum(saved.id, renamed, 'New');
    final found = user.savedAlbum(UserLibrary.albumSaveKey(renamed))!;
    expect((found.id, found.name), (saved.id, 'New'));
    expect(found.trackIds, ['saavn:1']);
    expect(user.savedAlbum(UserLibrary.albumSaveKey(online)), isNull);
    expect(user.savedAlbums, hasLength(1));
  });
}
