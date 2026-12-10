import 'dart:io';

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
}
