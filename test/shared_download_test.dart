import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/album_folders.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String id, {String title = 'Revenge', int seconds = 121}) => Track(
    id: 'yt:$id', title: title, artist: 'Someone', album: '17', duration: Duration(seconds: seconds),
    origin: TrackOrigin.youtube, uri: 'ytdlp:$id');

void main() {
  late Directory dir;
  late UserLibrary user;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('arion_shared');
    user = await UserLibrary.load(directory: dir);
  });
  tearDown(() async {
    await user.flush();
    user.dispose();
  });

  File download(Track t) {
    final file = File('${dir.path}/${t.title}.m4a')..writeAsStringSync('audio');
    user.markDownloaded(t, file.path);
    return file;
  }

  test('a liked song saved again with its album is downloaded once', () async {
    final liked = song('a'), onAlbum = song('b', seconds: 122);
    user.like(liked);
    final file = download(liked);
    user.saveAlbum('17', [onAlbum]);
    user.setOffline(user.savedAlbums.single, true);
    expect(user.shareDownload(onAlbum), isTrue);
    expect(user.downloadedPath(onAlbum), file.path);

    // Into the album's folder, and both still find it.
    await AlbumFolders(user, root: () => dir.path).sort();
    expect(user.downloadedPath(liked), '${dir.path}/17/Revenge.m4a');
    expect(user.downloadedPath(onAlbum), user.downloadedPath(liked));

    // The file stays until neither wants it.
    final moved = File(user.downloadedPath(liked)!);
    expect(user.likedOnlyDownloads, isEmpty);
    user.unlike(liked);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(moved.existsSync(), isTrue);
    user.removeSavedAlbum(user.savedAlbums.single);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(moved.existsSync(), isFalse);
  });

  test('a copy removed while the file moves takes none of the others’ along', () async {
    for (final both in [false, true]) {
      final liked = song('a$both', title: 'Moving $both'), onAlbum = song('b$both', title: 'Moving $both');
      user.like(liked);
      final file = download(liked);
      final album = 'Album $both';
      user.saveAlbum(album, [onAlbum]);
      user.setOffline(user.savedAlbums.singleWhere((a) => a.name == album), true);
      expect(user.shareDownload(onAlbum), isTrue);
      expect(user.downloadedPath(onAlbum), file.path);
      var asked = 0;
      // Asked once for the plan and once more before the file moves.
      await AlbumFolders(user, root: () => dir.path, busy: (id) {
        if (id == liked.id && ++asked == 2) {
          user.unlike(liked);
          if (both) user.removeSavedAlbum(user.savedAlbums.singleWhere((a) => a.name == album));
        }
        return false;
      }).sort();
      expect(asked, greaterThanOrEqualTo(2));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final moved = File('${dir.path}/$album/Moving $both.m4a');
      expect(moved.existsSync(), !both);
      expect(file.existsSync(), isFalse);
      expect(moved.parent.existsSync(), !both);
      await user.flush();
      final again = await UserLibrary.load(directory: dir);
      expect(again.downloadedPath(onAlbum), both ? isNull : moved.path);
      again.dispose();
    }
  });

  test('a copy waiting for the same song gets the file too', () {
    final liked = song('a'), other = song('b');
    user.likeAll([liked, other]);
    final file = download(liked);
    expect(user.downloadedPath(other), file.path);
  });

  test('files downloaded twice before become one', () async {
    final liked = song('a'), onAlbum = song('b');
    user.like(liked);
    user.saveAlbum('17', [onAlbum]);
    user.setOffline(user.savedAlbums.single, true);
    final first = File('${dir.path}/Revenge.m4a')..writeAsStringSync('audio');
    user.markDownloaded(onAlbum, first.path);
    // As earlier versions left it: a second file of its own.
    final second = File('${dir.path}/Revenge (2).m4a')..writeAsStringSync('audio');
    user.moveDownload(user.downloadedPath(liked)!, second.path);
    user.markDownloaded(liked, second.path);
    user.markDownloaded(onAlbum, '${dir.path}/Revenge.m4a');
    expect(user.downloadedPath(liked), second.path);

    // Not while one of them plays.
    expect(await user.mergeDownloads(busy: (_) => true), (removed: false, waiting: true));
    expect(second.existsSync(), isTrue);

    await AlbumFolders(user, root: () => dir.path).sort();
    expect(user.downloadedPath(liked), user.downloadedPath(onAlbum));
    expect(dir.listSync(recursive: true).where((f) => f.path.endsWith('.m4a')), hasLength(1));
  });

  test('a copy is deleted only after the library is saved with the other one', () async {
    final liked = song('a'), onAlbum = song('b');
    user.like(liked);
    user.saveAlbum('17', [onAlbum]);
    user.setOffline(user.savedAlbums.single, true);
    final first = File('${dir.path}/Revenge.m4a')..writeAsStringSync('audio');
    user.markDownloaded(onAlbum, first.path);
    final second = File('${dir.path}/Revenge (2).m4a')..writeAsStringSync('audio');
    user.moveDownload(user.downloadedPath(liked)!, second.path);
    user.markDownloaded(liked, second.path);
    user.markDownloaded(onAlbum, first.path);
    await user.flush();

    // The library can't be written: both files stay, and so do both entries.
    final blocker = Directory('${dir.path}/library.json.tmp')..createSync();
    expect(await user.mergeDownloads(), (removed: false, waiting: true));
    expect(first.existsSync() && second.existsSync(), isTrue);
    expect(user.downloadedPath(liked), second.path);

    // Once it can be, they become one.
    blocker.deleteSync();
    expect(await user.mergeDownloads(), (removed: true, waiting: false));
    expect(user.downloadedPath(liked), user.downloadedPath(onAlbum));
    expect([first, second].where((f) => f.existsSync()), hasLength(1));
  });

  test('a different file is never deleted as a duplicate', () async {
    final liked = song('a'), onAlbum = song('b');
    final list = user.createPlaylist('Both', tracks: [liked, onAlbum]);
    user.setOffline(list, true);
    final clean = File('${dir.path}/clean.mp3')..writeAsStringSync('clean');
    final other = File('${dir.path}/explicit.flac')..writeAsStringSync('other');
    user.markDownloaded(liked, clean.path);
    user.moveDownload(user.downloadedPath(onAlbum)!, other.path);
    user.markDownloaded(onAlbum, other.path);
    user.markDownloaded(liked, clean.path);
    expect(await user.mergeDownloads(), (removed: false, waiting: false));
    expect(clean.existsSync() && other.existsSync(), isTrue);
    expect(user.downloadedPath(onAlbum), other.path);
  });

  test('a move stopped before it was saved is put right at the next start', () async {
    final liked = song('a');
    user.like(liked);
    final from = download(liked), to = '${dir.path}/moved.m4a';
    expect(await user.planMoves({from.path: to}), isTrue);
    from.renameSync(to);
    final again = await UserLibrary.load(directory: dir);
    expect(again.downloadedPath(liked), to);
  });

  test('another version is its own download', () {
    user.like(song('a'));
    download(song('a'));
    expect(user.shareDownload(song('b', title: 'Revenge (Remix)')), isFalse);
    expect(user.shareDownload(song('c', seconds: 150)), isFalse);
  });
}
