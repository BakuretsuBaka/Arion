import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/export_track_identity.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Track song(String id) => Track(
  id: id,
  title: 'Song',
  artist: 'Artist',
  album: 'Album',
  duration: const Duration(seconds: 120),
  uri: 'ytdlp:$id',
  origin: TrackOrigin.youtube,
);

void main() {
  late Directory dir;
  late UserLibrary user;
  late LibraryService library;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion-opened-track');
    user = await UserLibrary.load(directory: dir);
    library = LibraryService(user);
  });

  tearDown(() async {
    library.dispose();
    await user.flush();
    user.dispose();
    await dir.delete(recursive: true);
  });

  File mp3(String name) {
    final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
    return File(p.join(dir.path, name))
      ..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
  }

  test('an existing shared download opens as the liked source track', () async {
    final albumTrack = song('yt:album');
    final liked = song('yt:liked');
    user.saveAlbum('Album', [albumTrack]);
    user.setOffline(user.savedAlbums.single, true);
    final file = mp3('download.mp3');
    user.markDownloaded(albumTrack, file.path);
    user.like(liked);
    expect(user.shareDownload(liked), isTrue);
    user.updateTrack(liked.copyWith(title: 'My title'));

    final opened = await library.resolveOpenedFile(
      p.join(dir.path, '.', 'download.mp3'),
    );
    expect(opened?.id, liked.id);
    expect(opened?.title, 'My title');
    expect(user.isLiked(opened!), isTrue);
    expect(user.playableFile(opened), file.path);
    expect(library.tracks.every((track) => !track.isLocal), isTrue);
  });

  test(
    'a renamed export plays its selected copy under the original track ID',
    () async {
      final track = song('yt:original');
      user.like(track);
      final download = mp3('managed.mp3');
      user.markDownloaded(track, download.path);

      final file = mp3('exported.mp3');
      await ExportTrackIdentity.write(file.path, track.id);
      final renamed = await file.rename(p.join(dir.path, 'renamed.mp3'));

      final opened = (await library.resolveOpenedFile(renamed.path))!;
      expect(opened.id, track.id);
      expect(user.isLiked(opened), isTrue);
      expect(user.playableFile(user.resolveForDisplay(opened)), renamed.path);
      expect(user.playableFileForDisplay(opened), renamed.path);
      expect(user.downloadedPath(opened), download.path);
      expect(user.stored(track.id)?.uri, track.uri);
      expect(Track.fromJson(opened.toJson()).openedFile, isNull);

      await renamed.delete();
      expect(user.playableFile(opened), isNull);
      expect(user.playableFile(track), download.path);
    },
  );

  test(
    'an ordinary file and an export with an unknown track ID stay local',
    () async {
      final ordinary = mp3('ordinary.mp3');
      final unknown = mp3('unknown.mp3');
      await ExportTrackIdentity.write(unknown.path, 'yt:unknown');
      for (final file in [ordinary, unknown]) {
        final opened = await library.resolveOpenedFile(file.path);
        expect(opened?.id, 'local:${file.path}');
        expect(opened?.isLocal, isTrue);
      }
      expect(library.tracks, isEmpty);
    },
  );
}
