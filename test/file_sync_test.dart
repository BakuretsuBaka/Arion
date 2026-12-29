import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:arion/services/file_sync.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List bytes(int n, int seed) {
  final r = Random(seed);
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

/// The sending side as device_sync.dart serves it, without its encryption.
Future<HttpServer> serve(List<HostFile> Function() files) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final file = File(files()[int.parse(request.uri.pathSegments.last)].abs);
    final length = file.lengthSync();
    final start = int.tryParse(RegExp(r'^bytes=(\d+)-$').firstMatch(request.headers.value('range') ?? '')?[1] ?? '') ?? 0;
    if (start > 0) {
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${length - 1}/$length');
    }
    await request.response.addStream(file.openRead(start));
    await request.response.close();
  });
  return server;
}

void main() {
  late Directory tmp;
  late String music, other, dest;
  late HttpServer server;
  late FileSyncClient client;
  var shared = <HostFile>[];

  Future<void> share([List<String>? folders]) async =>
      shared = (await listSharedFiles(folders ?? [music, other, p.join(tmp.path, 'missing')], const {})).$1;

  SyncEntry entry(String path) {
    final i = shared.indexWhere((f) => f.rel == path);
    return SyncEntry(i, path, shared[i].size, shared[i].modifiedMs, shared[i].digest);
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('arion_sync');
    music = p.join(tmp.path, 'Music');
    other = p.join(tmp.path, 'x', 'Music'); // same folder name on purpose
    dest = p.join(tmp.path, 'dest');
    await Directory(p.join(music, 'Band', 'Album')).create(recursive: true);
    await Directory(other).create(recursive: true);
    File(p.join(music, 'Band', 'Album', '01 One.mp3')).writeAsBytesSync(bytes(300000, 1));
    File(p.join(music, 'two.flac')).writeAsBytesSync(bytes(5000, 2));
    File(p.join(music, 'notes.txt')).writeAsStringSync('not music');
    File(p.join(other, 'three.m4a')).writeAsBytesSync(bytes(1234, 3));
    await share();
    server = await serve(() => shared);
    client = FileSyncClient('127.0.0.1', server.port);
  });

  tearDown(() async {
    client.close();
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('lists only audio files, with unique folder names', () {
    expect(shared.map((f) => f.rel).toSet(), {'Music/Band/Album/01 One.mp3', 'Music/two.flac', 'Music (2)/three.m4a'});
  });

  test('a folder that can’t be read doesn’t leave the others out', () async {
    // (Root reads it all the same, so there this says nothing.)
    final closed = Directory(p.join(music, 'closed'))..createSync();
    Process.runSync('chmod', ['000', closed.path]);
    addTearDown(() => Process.runSync('chmod', ['700', closed.path]));
    await share([music]);
    expect(shared.map((f) => f.rel).toSet(), {'Music/Band/Album/01 One.mp3', 'Music/two.flac'});
  }, skip: Platform.isWindows);

  test('a file arrives whole, with its date', () async {
    final put = await client.fetch(entry('Music/Band/Album/01 One.mp3'), dest);
    expect(File(put).readAsBytesSync(), bytes(300000, 1));
    final source = File(p.join(music, 'Band', 'Album', '01 One.mp3')).lastModifiedSync();
    expect(File(put).lastModifiedSync().difference(source).inSeconds.abs(), lessThan(2));
    expect(Directory(dest).listSync(recursive: true).where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('continues a half-finished file', () async {
    final e = entry('Music/Band/Album/01 One.mp3');
    var asked = 0;
    // Stopped once a first piece has been written.
    await expectLater(client.fetch(e, dest, cancelled: () => asked++ > 0), throwsA(isA<SyncException>()));
    final part = Directory(p.dirname(FileSyncClient.destination(dest, e))).listSync().single as File;
    expect(part.lengthSync(), inExclusiveRange(0, e.size));
    await client.fetch(e, dest);
    expect(File(FileSyncClient.destination(dest, e)).readAsBytesSync(), bytes(300000, 1));
  });

  test('a file changed since it was listed is not taken for the old one', () async {
    final e = entry('Music/two.flac');
    File(p.join(music, 'two.flac')).writeAsBytesSync(bytes(5000, 7));
    await expectLater(client.fetch(e, dest), throwsA(isA<SyncException>()));
    expect(File(FileSyncClient.destination(dest, e)).existsSync(), isFalse);
  });

  test('refuses to write through a linked destination directory', () async {
    final outside = await Directory(p.join(tmp.path, 'outside')).create();
    await Directory(dest).create();
    await Link(p.join(dest, 'Music')).create(outside.path);
    await expectLater(client.fetch(entry('Music/two.flac'), dest), throwsA(isA<SyncException>()));
    expect(outside.listSync(), isEmpty);
  }, skip: Platform.isWindows ? 'Creating symlinks can require privileges on Windows' : false);

  test('paths from another device are checked', () {
    for (final ok in ['Music/a.mp3', 'Music/Band/Album/01 One.flac', 'Music (2)/x.m4a']) {
      expect(FileSyncClient.safePath(ok), ok);
    }
    for (final bad in [
      '../a.mp3', 'Music/../../a.mp3', '/etc/a.mp3', 'C:/a.mp3', 'C:\\a.mp3', 'Music\\a.mp3', 'a.mp3', 'Music//a.mp3',
      'Music/a.txt', 'Music/.', '', 'Music/a.mp3\u0000'
    ]) {
      expect(FileSyncClient.safePath(bad), isNull, reason: bad);
    }
    expect(FileSyncClient.safePath(5), isNull);
  });

  test('a file that appears under the name while one arrives is left alone', () async {
    final e = entry('Music/two.flac');
    final there = File(FileSyncClient.destination(dest, e));
    final put = await client.fetch(e, dest, keepExisting: true, cancelled: () {
      if (!there.existsSync()) there.writeAsStringSync('mine');
      return false;
    });
    expect(there.readAsStringSync(), 'mine');
    expect(put, endsWith('two (2).flac'));
    expect(File(put).lengthSync(), 5000);
  });

  group('digests', () {
    late String song;
    setUp(() => song = p.join(music, 'two.flac'));

    test('are reused, and an edited file is read again', () async {
      final (_, digests) = await listSharedFiles([music], const {});
      expect(digests[song]!.last, sha256.convert(bytes(5000, 2)).toString());
      // Stale but matching: reused.
      final kept = {song: [...digests[song]!.take(3), 'f' * 64]};
      expect((await listSharedFiles([music], kept)).$2[song]!.last, 'f' * 64);
      File(song).writeAsBytesSync(utf8.encode('edited'));
      expect((await listSharedFiles([music], kept)).$2[song]!.last, sha256.convert(utf8.encode('edited')).toString());
    });

    test('notice an edit that keeps size and modified time', () async {
      final (_, digests) = await listSharedFiles([music], const {});
      final modified = File(song).lastModifiedSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      File(song)
        ..writeAsBytesSync(bytes(5000, 9))
        ..setLastModifiedSync(modified);
      expect((await listSharedFiles([music], digests)).$2[song]!.last, sha256.convert(bytes(5000, 9)).toString());
    }, skip: Platform.isWindows ? 'there the change time is the creation time' : false);
  });
}
