import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/song_identity.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/album_folders.dart';
import 'package:arion/services/artist_images.dart';
import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/genre_lookup.dart';
import 'package:arion/services/loudness.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/api_host_pool.dart';
import 'package:arion/sources/podcasts.dart';
import 'package:arion/sources/saavn.dart';
import 'package:arion/sources/soundcloud_web.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/ui/widgets/song_selection.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart' show Media;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _song(String id, {String artist = 'Band'}) =>
    Track(id: id, title: 'Song $id', artist: artist, origin: TrackOrigin.saavn, uri: 'https://example.com/$id', duration: const Duration(minutes: 3));

Directory _folder() {
  final dir = Directory.systemTemp.createTempSync('arion_swarm');
  addTearDown(() => dir.existsSync() ? dir.deleteSync(recursive: true) : null);
  return dir;
}

void main() {
  test('a song that is gone doesn’t make SoundCloud’s key be read again', () async {
    var keys = 0;
    final web = SoundCloudWeb(get: (uri) async {
      if (uri.host == 'soundcloud.com') {
        keys++;
        return '<script src="https://a-v2.sndcdn.com/assets/app.js"></script>';
      }
      if (uri.host == 'a-v2.sndcdn.com') return 'client_id:"${'k' * 32}"';
      throw SourceHttpException(uri, 404);
    });
    await expectLater(web.get('/gone'), throwsA(isA<SourceHttpException>()));
    expect(keys, 1);
  });

  test('one odd song doesn’t cost the rest of Saavn’s results', () async {
    final source = SaavnSource(fetch: (uri) async => jsonEncode({
      'results': [
        {'id': '1', 'token': 'a', 'title': 'Odd', 'more_info': <Object>[], 'perma_url': 5},
        {'id': '2', 'token': 'b', 'title': 'Fine'},
      ],
    }));
    expect((await source.searchAlbums('x')).map((r) => r.title), contains('Fine'));
  });

  test('a feed in an older encoding keeps its accents', () {
    const text = '<?xml version="1.0" encoding="ISO-8859-1"?><title>Café “News”</title>';
    final bytes = [for (final c in text.codeUnits) switch (c) { 0x201c => 0x93, 0x201d => 0x94, _ => c }];
    expect(PodcastSource.decodeFeed(bytes), text);
    expect(PodcastSource.decodeFeed(utf8.encode(text)), text);
  });

  test('a song skipped past isn’t measured when its turn comes', () async {
    final first = Completer<void>();
    final read = <String>[];
    final service = LoudnessService(_folder(), meter: (media) async {
      read.add(media.uri);
      if (read.length == 1) await first.future;
      return (lufs: -9.0, peak: -1.0);
    });
    final all = [for (final id in ['a', 'b', 'c']) service.measure(id, Media('/$id.mp3'), wanted: () => id != 'b')];
    await pumpEventQueue();
    first.complete();
    expect(await all[1], isNull);
    await Future.wait(all);
    expect(read.map(p.basename), ['a.mp3', 'c.mp3']);
    // Played after all, later.
    expect(await service.measure('b', Media('/b.mp3')), isNotNull);
    service.save();
  });

  test('lyrics that can’t be reached aren’t asked for again at once', () async {
    final dir = _folder();
    final service = LyricsService(client: MockClient((_) async => throw http.ClientException('down')), dir: () async => dir);
    addTearDown(service.dispose);
    expect(await service.get(_song('a')), isNull);
    expect(service.knownMissing(_song('a')), isFalse);
    expect(service.justFailed(_song('a')), isTrue);
    await service.retry(_song('a'));
    expect(service.justFailed(_song('a')), isFalse);
  });

  test('downloads on a drive that isn’t connected are still there when it is back', () async {
    final dir = _folder(), drive = Directory(p.join(_folder().path, 'drive'))..createSync();
    final file = File(p.join(drive.path, 'a.mp3'))..writeAsStringSync('a');
    final gone = File(p.join(drive.path, 'b.mp3'))..writeAsStringSync('b');
    final user = await UserLibrary.load(directory: dir, downloadFolder: drive.path);
    for (final (id, f) in [('a', file), ('b', gone)]) {
      user.like(_song(id));
      user.markDownloaded(_song(id), f.path);
    }
    await user.flush();
    drive.renameSync('${drive.path}.away');
    final without = await UserLibrary.load(directory: dir, downloadFolder: drive.path);
    expect(without.downloadedPath(_song('a')), isNull);
    without.like(_song('c'));
    await without.flush();
    Directory('${drive.path}.away').renameSync(drive.path);
    gone.deleteSync();
    final back = await UserLibrary.load(directory: dir, downloadFolder: drive.path);
    expect(back.downloadedPath(_song('a')), file.path);
    // One file missing from a folder that is there is gone.
    expect(back.downloadedPaths, [file.path]);
  });

  test('songs taken out of Liked Songs come back with their date', () async {
    final user = await UserLibrary.load(directory: _folder());
    user.likeAll([_song('a'), _song('b')], at: {'a': DateTime(2020), 'b': DateTime(2021)});
    final asked = <String>[];
    user.onLiked = (tracks) => asked.addAll([for (final t in tracks) t.id]);
    user.unlikeUndoably([_song('a')]);
    expect(user.isLiked(_song('a')), isFalse);
    expect(user.undoRemoval(), isTrue);
    expect(user.isLiked(_song('a')), isTrue);
    expect(user.likedAt(_song('a')), DateTime(2020));
    expect(asked, ['a']);
    await user.flush();
  });

  test('a song’s identity follows what is known about artist names', () {
    final t = _song('x', artist: 'Mock One & Mock Two');
    final before = SongIdentity.keyOf(t), genre = GenreLookup.key(t);
    expect(SongIdentity.keyOf(t), before);
    Track.wholeArtistNames.add('mock one & mock two');
    addTearDown(() => Track.wholeArtistNames.remove('mock one & mock two'));
    expect(SongIdentity.keyOf(t), isNot(before));
    expect(GenreLookup.key(t), isNot(genre));
  });

  test('covers that are saved already aren’t announced again', () async {
    final cache = ArtworkCache(_folder());
    const url = 'https://example.invalid/a.jpg';
    File(p.join(cache.directory.path, sha256.convert(utf8.encode(url)).toString()))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    var told = 0;
    cache.addListener(() => told++);
    await cache.backfill([_song('a').copyWith(artUrl: url)]);
    expect(told, 0);
  });

  test('an artist whose lookup failed isn’t asked for with every rebuild', () async {
    var asked = 0;
    final images = ArtistImageService(YouTubeMusicSource(), lookups: [(_) async {
      asked++;
      throw const SocketException('down');
    }]);
    await images.load(directory: _folder());
    for (var i = 0; i < 3; i++) {
      images.pathFor('Somebody');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(asked, 1);
    images
      ..offline = true
      ..offline = false
      ..pathFor('Somebody');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(asked, 2);
  });

  testWidgets('album folders are only sorted when songs or downloads changed', (tester) async {
    final dir = _folder();
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    var busy = 0;
    user.like(_song('a'));
    final folders = AlbumFolders(user, root: () {
      busy++;
      return dir.path;
    });
    folders.libraryChanged();
    folders.dispose();
    final once = busy;
    user.follow('Somebody');
    folders.libraryChanged();
    expect(busy, once + 1);
    await tester.pump(const Duration(seconds: 2));
    expect(busy, once + 1, reason: 'nothing was sorted');
  });

  test('picked songs follow the list and what is picked', () {
    final s = Selection()..tracks = [_song('a'), _song('b'), _song('c')];
    s.click(_song('a'), toggle: true, range: false);
    final one = s.chosen;
    expect(identical(s.chosen, one), isTrue);
    s.click(_song('c'), toggle: true, range: false);
    expect([for (final t in s.chosen) t.id], ['a', 'c']);
    s.tracks = [_song('c')];
    expect([for (final t in s.chosen) t.id], ['c']);
  });

  testWidgets('a liked song is only removed once you say so, with an Undo at the right', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'locale': 'de'});
    final dir = _folder();
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!..like(_song('a'));
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(MultiProvider(
      providers: [ChangeNotifierProvider.value(value: user), ChangeNotifierProvider.value(value: settings)],
      child: MaterialApp(theme: ThemeData(splashFactory: NoSplash.splashFactory), home: Scaffold(body: LikeButton(track: _song('a')))),
    ));
    await tester.tap(find.byType(LikeButton));
    await tester.pumpAndSettle();
    expect(user.isLiked(_song('a')), isTrue);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(user.isLiked(_song('a')), isTrue);
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(find.byType(LikeButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(user.isLiked(_song('a')), isFalse);
    final said = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.textContaining('Removed from Liked Songs')));
    final undo = tester.getRect(find.byType(SnackBarAction));
    expect(undo.left, greaterThanOrEqualTo(said.right));
    expect(undo.center.dy, closeTo(said.center.dy, 2));
    expect(undo.right, greaterThan(350));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(user.isLiked(_song('a')), isTrue);
    await tester.pump(const Duration(seconds: 1));
  });
}
