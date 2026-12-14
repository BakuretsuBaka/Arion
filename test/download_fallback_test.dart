import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late HttpServer server;
  late DownloadService downloads;
  final saved = <(String, String)>[];

  Track song(String id, String path) => Track(
    id: id,
    title: 'Night Drive',
    artist: 'The Owls',
    origin: TrackOrigin.saavn,
    uri: 'http://127.0.0.1:${server.port}/$path',
    downloadExtension: 'm4a',
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion_dl_fallback');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      if (request.uri.path.startsWith('/gone')) {
        request.response.statusCode = 404;
      } else {
        request.response.add(List.filled(64, 7));
      }
      request.response.close();
    });
    saved.clear();
    downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()))
      ..onDownloaded = (t, path) => saved.add((t.id, path));
  });

  tearDown(() async {
    downloads.dispose();
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  test('a download that fails takes the song from another source', () async {
    downloads.findReplacements = (_) => Stream.fromIterable([
      song('first', 'gone-first'),
      song('other', 'good'),
    ]);
    await downloads.download(song('wanted', 'gone'), dir.path);
    final job = downloads.jobs['wanted']!;
    expect(job.error, isNull);
    // Saved for the song that was asked for.
    expect(saved.single.$1, 'wanted');
    expect(File(saved.single.$2).lengthSync(), 64);
    expect(Directory(p.join(dir.path, '.staging')).existsSync() ? Directory(p.join(dir.path, '.staging')).listSync() : const [], isEmpty);
  });

  test('a one-off copy does too', () async {
    downloads.findReplacements = (_) => Stream.fromIterable([
      song('first', 'gone-first'),
      song('other', 'good'),
    ]);
    final file = await downloads.fetchCopy(song('wanted', 'gone'), Directory(p.join(dir.path, 'copy')));
    expect(file.lengthSync(), 64);
  });

  test('with no other copy the download fails as before', () async {
    downloads.findReplacements = (_) => const Stream.empty();
    await downloads.download(song('wanted', 'gone'), dir.path);
    expect(downloads.jobs['wanted']!.error, isNotNull);
    expect(saved, isEmpty);
  });

  test('a stand-in that fails too leaves the download failed', () async {
    downloads.findReplacements = (_) => Stream.value(song('other', 'gone'));
    await downloads.download(song('wanted', 'gone'), dir.path);
    expect(downloads.jobs['wanted']!.error, isNotNull);
    expect(saved, isEmpty);
  });

  test('a download that works asks nowhere else', () async {
    var asked = 0;
    downloads.findReplacements = (_) async* {
      asked++;
    };
    await downloads.download(song('wanted', 'good'), dir.path);
    expect((asked, saved.length), (0, 1));
  });
}
