import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/core/play_context.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('a backup can’t choose where a playlist’s picture is written', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final root = await Directory.systemTemp.createTemp('arion-backup-cover');
    addTearDown(() => root.delete(recursive: true));
    final data = await Directory(p.join(root.path, 'data')).create();
    final outside = await Directory(p.join(root.path, 'outside')).create();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => data.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final user = await UserLibrary.load(directory: data);
    addTearDown(user.dispose);
    await user.importData({
      'playlists': [
        for (final (id, ext) in [
          ('pl_1', 'png'),
          (p.join(outside.path, 'a'), 'jpg'),
          ('../../outside/b', 'plist'),
          ('pl_2', '/../../../outside/c'),
        ])
          {'id': id, 'name': 'x', 'created': 0, 'tracks': <String>[], 'coverData': base64Encode([1, 2, 3]), 'coverExt': ext},
      ],
    });
    await user.flush();
    expect(outside.listSync(), isEmpty);
    expect(user.playlists, hasLength(4));
    for (final pl in user.playlists) {
      expect(p.dirname(pl.cover!), p.join(data.path, 'playlist_covers'));
      expect(File(pl.cover!).readAsBytesSync(), [1, 2, 3]);
    }
    expect([for (final pl in user.playlists) p.extension(pl.cover!)], ['.png', '.jpg', '.jpg', '.jpg']);
  });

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
      await user.flush(); // waits for the save itself, not a guessed time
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
