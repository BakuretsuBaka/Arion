import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/core/play_context.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'history persists independently and restores recent album tracks',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'arion-history-save',
      );
      addTearDown(() => directory.delete(recursive: true));
      final user = await UserLibrary.load(directory: directory);
      addTearDown(user.dispose);
      final track = Track(
        id: 'song',
        title: 'Recent song',
        origin: TrackOrigin.saavn,
        uri: 'https://example.com/song.m4a',
      );
      final recent = PlayContext.collection(
        title: 'Recent album',
        subtitle: '',
        isAlbum: true,
        tracks: [track],
      );
      user.addRecentContext(recent, [track]);
      final saved = File(p.join(directory.path, 'library-history.json'));
      for (var i = 0; i < 50 && !await saved.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(await saved.exists(), isTrue);
      expect(
        await File(p.join(directory.path, 'library.json')).exists(),
        isFalse,
      );
      final reopened = await UserLibrary.load(directory: directory);
      addTearDown(reopened.dispose);
      expect(reopened.recent.single.context?.title, recent.title);
      expect(reopened.stored(track.id)?.uri, track.uri);
    },
  );

  test(
    'file checks update the library display after a file disappears',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'arion-display-files',
      );
      addTearDown(() => directory.delete(recursive: true));
      final user = await UserLibrary.load(directory: directory);
      addTearDown(user.dispose);
      final path = p.join(directory.path, 'removed.wav');
      final track = Track(
        id: 'local:$path',
        title: 'Removed',
        origin: TrackOrigin.local,
        path: path,
        uri: path,
      );
      final invalidated = Completer<void>();
      user.addListener(() => invalidated.complete());

      // The row can use its indexed path while the check is pending.
      expect(user.playableFileForDisplay(track), path);
      // Playback still checks the file at the point of use.
      expect(user.playableFile(track), isNull);
      await invalidated.future.timeout(const Duration(seconds: 5));
      expect(user.playableFileForDisplay(track), isNull);
    },
  );

  test(
    'recent history keeps derived collections until library membership changes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'arion-library-cache',
      );
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        await directory.delete(recursive: true);
      });
      final user = await UserLibrary.load(directory: directory);
      final library = LibraryService(user);
      addTearDown(library.dispose);
      final track = Track(
        id: 'song',
        title: 'Song',
        artist: 'Artist',
        album: 'Album',
        origin: TrackOrigin.saavn,
        uri: 'https://example.com/song.m4a',
      );

      user.toggleLike(track);
      final albums = library.albums;
      final artists = library.artists;
      final sorted = library.sorted(SongSort.title, reverse: true);
      user.addRecent(track);
      expect(library.albums, same(albums));
      expect(library.artists, same(artists));
      expect(library.sorted(SongSort.title, reverse: true), same(sorted));
      expect(library.search('ARTIST'), [track]);

      user.toggleLike(track);
      expect(library.albums, isEmpty);
      expect(library.artists, isEmpty);
      expect(library.sorted(SongSort.title, reverse: true), isEmpty);
      expect(library.search('artist'), isEmpty);
    },
  );

  test(
    'incremental scans reuse unchanged tracks and reflect file changes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'arion-incremental-scan',
      );
      addTearDown(() => directory.delete(recursive: true));
      final user = await UserLibrary.load(directory: directory);
      final library = LibraryService(user);
      addTearDown(library.dispose);
      final first = File(p.join(directory.path, 'Artist - First.wav'))
        ..writeAsBytesSync([1]);
      final second = File(p.join(directory.path, 'Artist - Second.wav'))
        ..writeAsBytesSync([2]);

      await library.scan([directory.path]);
      final one = library.byId('local:${first.path}');
      final two = library.byId('local:${second.path}');
      final sort = library.sorted(SongSort.artist);
      expect(one?.title, 'First');
      expect(two?.title, 'Second');

      await library.scan([directory.path]);
      expect(library.sorted(SongSort.artist), same(sort));

      first.writeAsBytesSync([1, 2, 3]);
      await library.scan([directory.path]);
      expect(library.byId('local:${first.path}'), isNot(same(one)));
      expect(library.byId('local:${second.path}'), same(two));

      first.deleteSync();
      await library.scan([directory.path]);
      expect(library.byId('local:${first.path}'), isNull);
      expect(library.byId('local:${second.path}'), same(two));
    },
  );
}
