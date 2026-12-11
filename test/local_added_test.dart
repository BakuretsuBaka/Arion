import 'dart:io';

import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a song copied in today is the most recently added, however old the file', () async {
    final root = Directory.systemTemp.createTempSync('arion_added');
    final music = Directory('${root.path}/music')..createSync();
    final data = Directory('${root.path}/data')..createSync();
    final user = await UserLibrary.load(directory: data);
    File file(String name) => File('${music.path}/$name.mp3')..writeAsStringSync(name);
    file('Here before');
    final library = LibraryService(user, artworkDirectory: Directory('${data.path}/covers'));
    await library.scan([music.path]);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    file('Copied in').setLastModifiedSync(DateTime(2001));
    await library.scan([music.path]);
    List<String> recent(LibraryService l) => [for (final t in l.sorted(SongSort.recentlyAdded)) t.title];
    expect(recent(library), ['Copied in', 'Here before']);

    // And stays so after a restart.
    final again = LibraryService(user, artworkDirectory: Directory('${data.path}/covers'));
    await again.scan([music.path]);
    expect(recent(again), ['Copied in', 'Here before']);
    library.dispose();
    again.dispose();
    user.dispose();
  });
}
