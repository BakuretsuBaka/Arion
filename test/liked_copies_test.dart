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
    user.addRecent(dropped);
    user.noteOwnLink(dropped.id, 'https://example.com/song');
    final already = (await library.resolveOpenedFile(mine.path))!;
    user.like(already);
    await copies.keep([dropped, already]);
    final copy = p.join(music.path, 'Liked', 'Dropped.mp3');
    expect(user.likedIds.toSet(), {'local:$copy', already.id});
    expect(playlist.trackIds, ['local:$copy']);
    expect(user.ownLink('local:$copy'), 'https://example.com/song');
    expect(user.recent.single.track!.id, 'local:$copy');
    // Dragged in again, it is still the song you liked.
    expect((await library.resolveOpenedFile(file.path))!.id, 'local:$copy');
    // Another song of the same size in its place is not.
    file.writeAsStringSync('new song');
    expect((await library.resolveOpenedFile(file.path))!.id, dropped.id);
    file.deleteSync();
    expect(user.playableFile(library.byId('local:$copy')!), copy);
    await user.flush();
    user.dispose();
  });

  test('one failed copy does not stop the next', () async {
    final root = Directory.systemTemp.createTempSync('arion_liked_fail');
    addTearDown(() => root.deleteSync(recursive: true));
    final files = [for (final name in ['one', 'two']) File(p.join(root.path, '$name.mp3'))..writeAsStringSync(name)];
    final user = await UserLibrary.load(directory: Directory(p.join(root.path, 'data'))..createSync());
    final library = LibraryService(user);
    var broken = true;
    final copies = LikedCopies(
      user: user,
      library: library,
      enabled: () => true,
      folders: () => const [],
      // Not a file system problem, the kind that used to stick.
      keepIn: () => broken ? throw StateError('broken') : p.join(root.path, 'Liked'),
      skip: '',
    );
    final one = (await library.resolveOpenedFile(files[0].path))!;
    final two = (await library.resolveOpenedFile(files[1].path))!;
    user.like(one);
    await copies.keep([one]);
    broken = false;
    user.like(two);
    await copies.keep([two]);
    expect(user.likedIds, contains('local:${p.join(root.path, 'Liked', 'two.mp3')}'));
    await user.flush();
    user.dispose();
  });
}
