import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('folders keep playlists, survive a restart and a backup', () async {
    final dir = await Directory.systemTemp.createTemp('arion_folder');
    final other = await Directory.systemTemp.createTemp('arion_folder2');
    addTearDown(() async {
      await dir.delete(recursive: true);
      await other.delete(recursive: true);
    });
    final user = await UserLibrary.load(directory: dir);
    final folder = user.createFolder(' Gym ');
    final pl = user.createPlaylist('Run');
    user.moveToFolder(pl, folder);
    await user.flush();

    final again = await UserLibrary.load(directory: dir);
    expect([again.folders.single.name, again.folderOf(again.playlists.single)?.name], ['Gym', 'Gym']);
    final imported = await UserLibrary.load(directory: other);
    await imported.importData(await again.exportData());
    expect(imported.folderOf(imported.playlists.single)?.name, 'Gym');

    again.deleteFolder(again.folders.single);
    expect(again.playlists.single.folder, isNull);
    user.dispose();
    again.dispose();
    imported.dispose();
  });

  test('a backup holds no path of a local file, not even as a date', () async {
    final dir = await Directory.systemTemp.createTemp('arion_portable');
    addTearDown(() => dir.delete(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final online = Track(id: 'saavn:1', title: 'On', artist: 'x', origin: TrackOrigin.saavn, uri: 'https://x.invalid/1');
    final local = Track(id: 'local:/Users/me/secret/Mine.mp3', title: 'Mine', artist: 'x', origin: TrackOrigin.local, uri: '/Users/me/secret/Mine.mp3', path: '/Users/me/secret/Mine.mp3');
    user.createPlaylist('Mixed', tracks: [online, local]);
    final json = jsonEncode(await user.exportData());
    expect(json, isNot(contains('secret')));
    expect(json, contains('saavn:1'));
    final back = await UserLibrary.load(directory: await Directory.systemTemp.createTemp('arion_portable2'));
    await back.importData(jsonDecode(json) as Map<String, dynamic>);
    expect(back.playlists.single.added.keys, ['saavn:1']);
    user.dispose();
    back.dispose();
  });
}
