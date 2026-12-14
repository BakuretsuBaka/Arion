import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/export_track_identity.dart';
import 'package:arion/services/library.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('an exported FLAC keeps its audio frames and existing tags', () async {
    final dir = await Directory.systemTemp.createTemp('arion-flac-export');
    addTearDown(() => dir.delete(recursive: true));
    final original = base64Decode(_flacFixture);
    final file = File(p.join(dir.path, 'song.flac'))..writeAsBytesSync(original);
    await ExportTrackIdentity.write(file.path, 'song-a');
    final taggedSize = file.lengthSync();
    await ExportTrackIdentity.write(file.path, 'song-b');
    expect(file.lengthSync(), taggedSize);
    expect(ExportTrackIdentity.read(file.path), ExportTrackIdentity.keyFor('song-b'));
    expect(readMetadata(file).title, 'Original');
    final exported = file.readAsBytesSync();
    expect(exported.sublist(exported.length - 12), original.sublist(original.length - 12));
  });

  test(
    'offline library shows downloaded tracks and checks that the audio file exists',
    () async {
      final dir = await Directory.systemTemp.createTemp('arion-library');
      addTearDown(() => dir.delete(recursive: true));
      final audio = File(p.join(dir.path, 'download.m4a'))
        ..writeAsBytesSync([1]);
      final saved = Track(
        id: 'a',
        title: 'Saved',
        origin: TrackOrigin.saavn,
        uri: 'https://example.com/a',
      );
      final online = Track(
        id: 'b',
        title: 'Online',
        origin: TrackOrigin.saavn,
        uri: 'https://example.com/b',
      );
      File(p.join(dir.path, 'library.json')).writeAsStringSync(
        jsonEncode({
          'tracks': {'a': saved.toJson(), 'b': online.toJson()},
          'liked': {'a': 1, 'b': 2},
          'downloads': {'a': audio.path},
          'offline': ['p'],
          'playlists': [
            {
              'id': 'p',
              'name': 'Saved songs',
              'created': 0,
              'tracks': ['a'],
            },
          ],
        }),
      );
      final user = await UserLibrary.load(directory: dir);
      final library = LibraryService(user);
      expect(library.tracks, containsAll([saved, online]));
      library.offlineMode = true;
      expect(library.tracks, [saved]);
      expect(user.playableFile(saved), audio.path);
      expect(user.playableFile(online), isNull);
      expect(user.offlineProgress(user.playlists.single), (1, 1));
      final downloader = DownloadService(
        StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()),
        downloadedPath: user.downloadedPath,
      );
      await downloader.download(saved, dir.path);
      expect(downloader.jobs, isEmpty);
      audio.deleteSync();
      expect(user.playableFile(saved), isNull);
      expect(user.offlineProgress(user.playlists.single), (0, 1));
      expect(user.likedNotDownloaded, contains(saved));
    },
  );

  test('download covers survive reopening the app offline', () async {
    final dir = await Directory.systemTemp.createTemp('arion-covers');
    addTearDown(() => dir.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABVKMcJwAAAABJRU5ErkJggg==',
    );
    var requests = 0;
    server.listen((request) {
      requests++;
      request.response.headers.contentType = ContentType('image', 'png');
      request.response.add(png);
      request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/cover.png';
    await ArtworkCache(dir).cache(url);
    final offline = ArtworkCache(dir)..offline = true;
    expect(await File(offline.pathFor(url)!).readAsBytes(), png);
    await offline.cache('$url?missing');
    expect(requests, 1);
  });

  test('a download carries its cover when moved without Arion’s cache', () async {
    final dir = await Directory.systemTemp.createTemp('arion-embedded-cover');
    addTearDown(() => dir.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final audio = base64Decode(_flacFixture);
    final cover = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABVKMcJwAAAABJRU5ErkJggg==',
    );
    server.listen((request) {
      final image = request.uri.path == '/cover.png';
      request.response.headers.contentType = image
          ? ContentType('image', 'png')
          : ContentType('audio', 'flac');
      request.response.add(image ? cover : audio);
      request.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}';
    final cache = ArtworkCache(Directory(p.join(dir.path, 'covers')));
    final downloads = DownloadService(
      StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()),
      artwork: cache,
    );
    final track = Track(
      id: 'flac',
      title: 'Track',
      origin: TrackOrigin.archive,
      uri: '$url/track.flac',
      artUrl: '$url/cover.png',
    );
    await downloads.download(track, dir.path);
    final job = downloads.jobFor(track)!;
    expect(job.error, isNull);
    final moved = await File(job.path!).rename(p.join(dir.path, 'copied.flac'));
    await cache.directory.delete(recursive: true);

    final tags = readMetadata(moved, getImage: true);
    expect(tags.pictures.single.bytes, cover);
    expect(
      [tags.title, tags.artist, tags.album],
      ['Original', 'Artist', 'Album'],
    );
    final edited = await moved.readAsBytes();
    expect(
      edited.sublist(edited.length - 13),
      audio.sublist(audio.length - 13),
    );

    final user = await UserLibrary.load(directory: dir);
    final scanCovers = Directory(p.join(dir.path, 'local-covers'));
    final library = LibraryService(user, artworkDirectory: scanCovers);
    addTearDown(library.dispose);
    await library.scan([dir.path]);
    final indexed = library.byId('local:${moved.path}')!;
    expect(indexed.artBytes, isNull);
    expect(await File(indexed.artPath!).readAsBytes(), cover);

    final reopened = LibraryService(user, artworkDirectory: scanCovers);
    addTearDown(reopened.dispose);
    await reopened.scan([dir.path]);
    expect(reopened.byId(indexed.id)!.artPath, indexed.artPath);

    final anotherCover = [...cover]..[cover.length - 1] = 0;
    await TrackMetadata.embedCover(
      moved.path,
      Uint8List.fromList(anotherCover),
    );
    expect(await moved.readAsBytes(), edited);
    cache.offline = true;
    await cache.cacheArchiveCover(track, localPath: moved.path);
    expect(cache.pathFor(track.artUrl), isNull);
    expect(await File(cache.archivePathFor(track)!).readAsBytes(), cover);
  });

  test('EQ resamples before the top band and can still be turned off', () {
    expect(audioFilterGraph(), isEmpty);
    expect(
      audioFilterGraph(eq: [0, 0, 0, 0, 6]),
      'format=format=floatp:srate=48000,lavfi=[equalizer=f=14000:t=o:w=1.5:g=6]',
    );
    // The same text CI plays through each platform's library.
    final check = File('tool/check_audio_filters.py').readAsStringSync();
    expect(check, contains("'${audioFilterGraph(eq: [0, 12, 0, 0, 0])}'"));
  });

  test(
    'writes and reads common FLAC tags while keeping the audio frame',
    () async {
      final dir = await Directory.systemTemp.createTemp('arion-tags');
      addTearDown(() => dir.delete(recursive: true));
      final original = base64Decode(_flacFixture);
      final file = File(p.join(dir.path, 'song.flac'))
        ..writeAsBytesSync(original);

      await TrackMetadata.write(
        file.path,
        title: 'Edited track',
        artist: 'Edited artist',
        album: 'Edited album',
      );
      final tags = readMetadata(file);
      expect(
        [tags.title, tags.artist, tags.album],
        ['Edited track', 'Edited artist', 'Edited album'],
      );
      final edited = file.readAsBytesSync();
      expect(
        edited.sublist(edited.length - 13),
        original.sublist(original.length - 13),
      );
    },
  );
}

// A generated 0.1-second, 22.05 kHz mono FLAC containing silence.
const _flacFixture =
    'ZkxhQwAAACIJAAkAAAANAAANBWIg8AAACJ1Rbz+oPZd9RMBQ4p5aHzQQhAAAXgwAAABMYXZmNjEuNy4xMDMEAAAADgAAAHRpdGxlPU9yaWdpbmFsDQAAAGFydGlzdD1BcnRpc3QLAAAAYWxidW09QWxidW0UAAAAZW5jb2Rlcj1MYXZmNjEuNy4xMDP/+HYIAAicJAAAAM6d';
