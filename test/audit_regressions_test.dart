import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/hls.dart';
import 'package:arion/services/snapshot_writer.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('arion-regressions');
    addTearDown(() => directory.delete(recursive: true));
  });

  test(
    'a cache-only artwork miss can be followed by a display fetch',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add([1, 2, 3]);
        request.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}/cover.png';
      final cache = ArtworkCache(directory);
      addTearDown(cache.dispose);
      final loaded = Completer<String>();
      cache.addListener(() {
        final path = cache.pathForDisplay(url);
        if (path != null && !loaded.isCompleted) loaded.complete(path);
      });
      expect(cache.pathFor(url), isNull);
      expect(cache.pathForDisplay(url, fetch: true), isNull);
      final file = File(
        await loaded.future.timeout(const Duration(seconds: 5)),
      );
      expect(await file.readAsBytes(), [1, 2, 3]);
    },
  );

  test('a failed snapshot is reported and later snapshots are saved', () async {
    final writer = SnapshotWriter();
    final file = File('${directory.path}/snapshot.json');
    await expectLater(writer.saveLatestJson(file, Object()), throwsA(anything));
    await writer.saveLatestJson(file, {'counter': 2});
    expect(await readJsonMap(file), {'counter': 2});
  });

  test('invalid playlist items leave the backup import unapplied', () async {
    final user = await UserLibrary.load(directory: directory);
    addTearDown(user.dispose);
    final track = Track(
      id: 'sample',
      title: 'Sample',
      origin: TrackOrigin.saavn,
    );
    await expectLater(
      user.importData({
        'tracks': {track.id: track.toJson()},
        'liked': {track.id: 1},
        'playlists': [
          {
            'id': 'playlist',
            'name': 'Playlist',
            'created': 0,
            'tracks': [1],
          },
        ],
      }),
      throwsA(isA<TypeError>()),
    );
    expect(user.isLiked(track), isFalse);
    expect(user.stored(track.id), isNull);
    expect(user.playlists, isEmpty);
  });

  test(
    'HLS resources at the same path on different hosts stay separate',
    () async {
      final client = MockClient(
        (req) async => req.url.path == '/index.m3u8'
            ? http.Response('#EXTM3U\n/audio.m4s\n', 200)
            : http.Response(req.url.host, 200),
      );
      final hls = HlsFlattener(directory, client: client);
      final first = await hls.flatten('https://first.invalid/index.m3u8');
      final second = await hls.flatten('https://second.invalid/index.m3u8');
      expect(first, isNot(second));
      expect(await File(first).readAsString(), 'first.invalid');
      expect(await File(second).readAsString(), 'second.invalid');
    },
  );
}
