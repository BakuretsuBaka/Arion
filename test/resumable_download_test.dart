import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  late Directory root;
  late HttpServer server;
  late Track track;
  late StreamResolver resolver;
  final audio = Random(23).nextBytes(256 * 1024);
  final halfway = audio.length ~/ 2;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('arion-resume');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => root.delete(recursive: true));
    addTearDown(() => server.close(force: true));
    resolver = StreamResolver(MusifySource(), YtDlp(), KhinsiderSource());
    track = Track(
      id: 'fixture',
      title: 'Track',
      origin: TrackOrigin.saavn,
      uri: 'http://127.0.0.1:${server.port}/track.mp3',
    );
  });

  test(
    'a broken transfer automatically resumes at the saved byte offset',
    () async {
      final ranges = <String?>[];
      server.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        if (ranges.length == 1) {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.write(
            'HTTP/1.1 200 OK\r\nContent-Length: ${audio.length}\r\nETag: "fixture"\r\nConnection: close\r\n\r\n',
          );
          socket.add(audio.sublist(0, halfway));
          await socket.flush();
          await socket.close();
          socket.destroy();
          return;
        }
        expect(request.headers.value(HttpHeaders.ifRangeHeader), '"fixture"');
        request.response
          ..statusCode = 206
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $halfway-${audio.length - 1}/${audio.length}',
          )
          ..headers.set(HttpHeaders.etagHeader, '"fixture"')
          ..contentLength = halfway
          ..add(audio.sublist(halfway));
        await request.response.close();
      });
      final downloads = DownloadService(resolver);
      addTearDown(downloads.dispose);
      await downloads.download(track, root.path);
      expect(ranges, [
        null,
        'bytes=$halfway-',
      ], reason: downloads.jobFor(track)?.error);
      expect(await File(downloads.jobFor(track)!.path!).readAsBytes(), audio);
    },
  );

  test(
    'Offline Mode pauses a transfer and a new service recovers its job',
    () async {
      final sentFirstHalf = Completer<void>();
      final allowEnd = Completer<void>();
      final ranges = <String?>[];
      server.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        final response = request.response;
        response.headers.set(HttpHeaders.etagHeader, '"fixture"');
        if (ranges.length == 1) {
          response.contentLength = audio.length;
          response.add(audio.sublist(0, halfway));
          await response.flush();
          sentFirstHalf.complete();
          await allowEnd.future;
          try {
            await response.close();
          } catch (_) {
            // The client closed its side when Offline Mode was enabled.
          }
        } else {
          expect(range, 'bytes=$halfway-');
          response
            ..statusCode = 206
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $halfway-${audio.length - 1}/${audio.length}',
            )
            ..contentLength = halfway
            ..add(audio.sublist(halfway));
          await response.close();
        }
      });
      final journal = Directory('${root.path}/jobs');
      final first = DownloadService(resolver, journal: journal);
      addTearDown(first.dispose);
      final running = first.download(track, root.path);
      await sentFirstHalf.future;
      // Wait until the bytes are on disk before simulating the mode change.
      var partialLength = 0;
      for (var i = 0; i < 100 && partialLength != halfway; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await for (final entity in root.list(recursive: true)) {
          if (entity is File && entity.path.endsWith('direct.part')) {
            partialLength = await entity.length();
          }
        }
      }
      expect(partialLength, halfway);
      first.offline = true;
      await running.timeout(const Duration(seconds: 5));
      allowEnd.complete();
      expect(first.jobFor(track)!.waiting, isTrue);
      expect(first.jobFor(track)!.done, isFalse);
      final finished = Completer<String>();
      final reopened = DownloadService(resolver, journal: journal)
        ..offline = true
        ..onDownloaded = (_, path) => finished.complete(path);
      addTearDown(reopened.dispose);
      await reopened.restore();
      expect(reopened.jobFor(track)!.waiting, isTrue);
      expect(ranges, [null]);
      reopened.offline = false;
      final path = await finished.future.timeout(const Duration(seconds: 5));
      expect(ranges, [null, 'bytes=$halfway-']);
      expect(await File(path).readAsBytes(), audio);
    },
  );
  test(
    'legacy offline batches recover missing songs without replacing finished files',
    () async {
      Track fixture(String id) => Track(
        id: id,
        title: id,
        origin: TrackOrigin.saavn,
        uri: 'http://127.0.0.1:${server.port}/$id.mp3',
      );
      final installed = fixture('installed');
      final liked = fixture('liked');
      final shared = fixture('shared');
      final playlist = fixture('playlist');
      final album = fixture('album');
      final online = fixture('online');
      final oldFile = await File(
        '${root.path}/original.mp3',
      ).writeAsBytes([1, 2, 3]);
      await File('${root.path}/library.json').writeAsString(
        jsonEncode({
          'tracks': {
            for (final item in [
              installed,
              liked,
              shared,
              playlist,
              album,
              online,
            ])
              item.id: item.toJson(),
          },
          'liked': {'installed': 4, 'liked': 3, 'shared': 2},
          'downloads': {installed.id: oldFile.path},
          'playlists': [
            {
              'id': 'offline',
              'name': 'Offline playlist',
              'created': 0,
              'tracks': ['shared', 'playlist'],
            },
            {
              'id': 'online',
              'name': 'Online playlist',
              'created': 0,
              'tracks': ['online'],
            },
          ],
          'albums': [
            {
              'id': 'album',
              'name': 'Offline album',
              'created': 0,
              'tracks': ['album'],
            },
          ],
          'offline': ['offline', 'album'],
        }),
      );
      final user = await UserLibrary.load(directory: root);
      addTearDown(user.dispose);
      final requests = <String>[];
      server.listen((request) {
        requests.add(request.uri.path);
        request.response.add([4, 5, 6]);
        request.response.close();
      });
      final journal = Directory('${root.path}/jobs');
      expect(await journal.exists(), isFalse);
      final downloaded = <String>{};
      final saved = Completer<void>();
      final service =
          DownloadService(
              resolver,
              journal: journal,
              downloadedPath: user.downloadedPath,
            )
            ..offline = true
            ..onDownloaded = (track, path) {
              user.markDownloaded(track, path);
              downloaded.add(track.id);
            }
            ..onRecorded = () async {
              await user.flush();
              if (downloaded.length == 4 && !saved.isCompleted) {
                saved.complete();
              }
            }
            ..shouldRecoverMissing = (track) =>
                user.requestsOfflineDownload(track, includeLiked: true);
      addTearDown(service.dispose);
      await service.restore();
      final pending = user.missingOfflineDownloads(includeLiked: true);
      expect(pending.map((item) => item.id), [
        'liked',
        'shared',
        'playlist',
        'album',
      ]);
      expect(
        user
            .missingOfflineDownloads(includeLiked: false)
            .map((item) => item.id),
        ['shared', 'playlist', 'album'],
      );
      service.recoverMissing(pending, root.path);
      service.recoverMissing(pending, root.path);
      expect(requests, isEmpty);
      service.offline = false;
      await saved.future.timeout(const Duration(seconds: 5));
      expect(
        requests,
        unorderedEquals([
          '/liked.mp3',
          '/shared.mp3',
          '/playlist.mp3',
          '/album.mp3',
        ]),
      );
      expect(user.missingOfflineDownloads(includeLiked: true), isEmpty);
      expect(await oldFile.readAsBytes(), [1, 2, 3]);
    },
  );
  for (final pause in [false, true]) {
    test(
      pause
          ? 'scheduled retry waits while Offline Mode is on'
          : 'a temporary failure retries later without a connectivity change',
      () async {
        var requests = 0;
        server.listen((request) async {
          final response = request.response;
          if (++requests <= 3) {
            response.statusCode = HttpStatus.serviceUnavailable;
          } else {
            response.add([1, 2, 3]);
          }
          await response.close();
        });
        final finished = Completer<String>();
        final service = DownloadService(
          resolver,
          retryDelay: const Duration(milliseconds: 100),
        )..onDownloaded = (_, path) => finished.complete(path);
        addTearDown(service.dispose);
        await service.download(track, root.path);
        expect(requests, 3);
        expect(service.jobFor(track)!.retryScheduled, isTrue);
        if (pause) {
          service.offline = true;
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(requests, 3);
          service.offline = false;
        }
        final path = await finished.future.timeout(const Duration(seconds: 5));
        expect(await File(path).readAsBytes(), [1, 2, 3]);
        expect(requests, 4);
        expect(service.jobFor(track)!.retryScheduled, isFalse);
      },
    );
  }

  test(
    'restarting keeps the retry deadline and holds overdue retries offline',
    () async {
      var requests = 0;
      server.listen((request) async {
        final response = request.response;
        if (++requests <= 3) {
          response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          response.add([5, 6, 7]);
        }
        await response.close();
      });
      final journal = Directory('${root.path}/jobs');
      final original = DownloadService(
        resolver,
        journal: journal,
        retryDelay: const Duration(minutes: 1),
      );
      await original.download(track, root.path);
      expect(requests, 3);
      original.dispose();

      final record = (await journal.list().toList()).whereType<File>().single;
      final data = jsonDecode(await record.readAsString()) as Map;
      expect(data['retryCount'], 1);
      expect(
        data['retryAtMs'],
        greaterThan(DateTime.now().millisecondsSinceEpoch),
      );

      final reopened = DownloadService(resolver, journal: journal);
      await reopened.restore();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(reopened.jobFor(track)!.retryScheduled, isTrue);
      expect(requests, 3);
      reopened.dispose();

      // Simulate enough time passing while Arion is closed for the retry to be due.
      data['retryAtMs'] = DateTime.now().millisecondsSinceEpoch - 1000;
      await record.writeAsString(jsonEncode(data));
      final finished = Completer<String>();
      final offline = DownloadService(resolver, journal: journal)
        ..offline = true
        ..onDownloaded = (_, path) => finished.complete(path);
      addTearDown(offline.dispose);
      await offline.restore();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(requests, 3);
      expect(offline.jobFor(track)!.retryScheduled, isTrue);
      offline.offline = false;
      expect(
        await File(
          await finished.future.timeout(const Duration(seconds: 5)),
        ).readAsBytes(),
        [5, 6, 7],
      );
      expect(requests, 4);
    },
  );

  test('a permanent response stays failed without repeated requests', () async {
    var requests = 0;
    server.listen((request) async {
      requests++;
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    });
    final service = DownloadService(
      resolver,
      retryDelay: const Duration(milliseconds: 10),
    );
    addTearDown(service.dispose);
    await service.download(track, root.path);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(requests, 1);
    expect(service.jobFor(track)!.error, 'HTTP 404');
    expect(service.jobFor(track)!.retryScheduled, isFalse);
  });
}

extension on Random {
  List<int> nextBytes(int count) =>
      List<int>.generate(count, (_) => nextInt(256));
}
