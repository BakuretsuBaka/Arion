import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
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
