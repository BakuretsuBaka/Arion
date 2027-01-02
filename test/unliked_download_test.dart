import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an unliked download is gone at once, not left as a file of your own', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = Directory.systemTemp.createTempSync('unliked');
    addTearDown(() => dir.deleteSync(recursive: true));
    final music = Directory('${dir.path}/music')..createSync();
    final file = File('${music.path}/song.mp3')..writeAsBytesSync([1, 2, 3]);
    final user = await UserLibrary.load(directory: dir);
    final library = LibraryService(user);
    addTearDown(library.dispose);
    final song = Track(id: 'yt:a', title: 'Song', artist: 'Band', origin: TrackOrigin.youtube, uri: 'ytdlp:a');
    user.like(song);
    user.markDownloaded(song, file.path);
    await library.scan([music.path]);
    expect(library.ownFiles, isEmpty);

    user.unlike(song);
    expect(library.ownFiles, isEmpty);
    expect(library.files, isEmpty);
    await user.flush();
  });
}
