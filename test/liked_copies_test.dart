import 'dart:io';

import 'package:arion/services/library.dart';
import 'package:arion/services/liked_copies.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a liked file from outside your folders is copied, and keeps its place', () async {
    final root = Directory.systemTemp.createTempSync('arion_liked');
    addTearDown(() => root.deleteSync(recursive: true));
    final downloads = Directory(p.join(root.path, 'Downloads'))..createSync();
    final music = Directory(p.join(root.path, 'Music'))..createSync();
    final file = File(p.join(downloads.path, 'Dropped.mp3'))..writeAsStringSync('the song');
    final mine = File(p.join(music.path, 'Kept.mp3'))..writeAsStringSync('another');
    final user = await UserLibrary.load(directory: Directory(p.join(root.path, 'data'))..createSync());
    final library = LibraryService(user);
    var on = false;
    final copies = LikedCopies(
      user: user,
      library: library,
      enabled: () => on,
      folders: () => [music.path],
      keepIn: () => p.join(music.path, 'Liked'),
      skip: p.join(root.path, 'jam'),
    );
    final dropped = (await library.resolveOpenedFile(file.path))!;
    final playlist = user.createPlaylist('P', tracks: [dropped]);
    user.like(dropped);
    await copies.keep([dropped]);
    expect(user.likedIds.single, dropped.id);

    on = true;
    user.noteOwnLink(dropped.id, 'https://example.com/song');
    final already = (await library.resolveOpenedFile(mine.path))!;
    user.like(already);
    await copies.keep([dropped, already]);
    final copy = p.join(music.path, 'Liked', 'Dropped.mp3');
    expect(user.likedIds.toSet(), {'local:$copy', already.id});
    expect(playlist.trackIds, ['local:$copy']);
    expect(user.ownLink('local:$copy'), 'https://example.com/song');
    // Dragged in again, it is still the song you liked.
    expect((await library.resolveOpenedFile(file.path))!.id, 'local:$copy');
    file.deleteSync();
    expect(user.playableFile(library.byId('local:$copy')!), copy);
    await user.flush();
    user.dispose();
  });
}
