import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:arion/services/file_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Uint8List bytes(int n, int seed) {
  final r = Random(seed);
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

void main() {
  digestCacheTests();
  late Directory tmp;
  late String music, other, dest;
  late FileSyncServer server;
  late FileSyncClient client;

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
    server = FileSyncServer([music, other, p.join(tmp.path, 'missing')], bindAddress: InternetAddress.loopbackIPv4);
    await server.start();
    client = FileSyncClient('127.0.0.1', server.port, server.token);
  });

  tearDown(() async {
    client.close();
    await server.stop();
    await tmp.delete(recursive: true);
  });

  test('shares only audio files, with unique folder names', () async {
    final m = await client.manifest();
    expect(m.map((e) => e.path).toSet(), {'Music/Band/Album/01 One.mp3', 'Music/two.flac', 'Music (2)/three.m4a'});
    expect(m.map((e) => e.folder).toSet(), {'Music', 'Music (2)'});
  });

  test('gets what is missing, skips what is there, keeps dates', () async {
    final m = await client.manifest();
    await Directory(p.join(dest, 'Music')).create(recursive: true);
    File(p.join(dest, 'Music', 'two.flac')).writeAsBytesSync(bytes(5000, 2)); // already here
    final todo = [for (final e in m) if (!await FileSyncClient.has(dest, e)) e];
    expect(todo.length, 2);
    final job = SyncJob(client, dest, todo);
    await job.run();
    expect((job.doneFiles, job.failed, job.error), (2, 0, null));
    expect(job.doneBytes, 300000 + 1234);
    expect(File(p.join(dest, 'Music', 'Band', 'Album', '01 One.mp3')).readAsBytesSync(), bytes(300000, 1));
    expect(File(p.join(dest, 'Music (2)', 'three.m4a')).readAsBytesSync(), bytes(1234, 3));
    final src = File(p.join(music, 'Band', 'Album', '01 One.mp3')).lastModifiedSync();
    expect(File(p.join(dest, 'Music', 'Band', 'Album', '01 One.mp3')).lastModifiedSync().difference(src).inSeconds.abs(), lessThan(2));
    expect(Directory(dest).listSync(recursive: true).where((e) => e.path.endsWith('.part')), isEmpty);
    // A second run has nothing left.
    expect([for (final e in m) if (!await FileSyncClient.has(dest, e)) e], isEmpty);
  });

  test('continues a half-finished file', () async {
    final m = await client.manifest();
    final e = m.firstWhere((e) => e.path.endsWith('01 One.mp3'));
    final target = FileSyncClient.destination(dest, e);
    var partialBytes = 0;
    await expectLater(
      client.fetch(e, dest, onBytes: (n) => partialBytes += n, cancelled: () => partialBytes > 0),
      throwsA(isA<SyncException>()),
    );
    expect(partialBytes, inExclusiveRange(0, e.size));
    final job = SyncJob(client, dest, [e]);
    await job.run();
    expect(job.failed, 0);
    expect(job.doneBytes, e.size - partialBytes);
    expect(File(target).readAsBytesSync(), bytes(300000, 1));
  });

  test('same-size changes invalidate existing copies and stale transfers', () async {
    final old = (await client.manifest()).firstWhere((e) => e.path.endsWith('01 One.mp3'));
    final target = File(FileSyncClient.destination(dest, old));
    await client.fetch(old, dest);
    var partialBytes = 0;
    await expectLater(
      client.fetch(old, dest, onBytes: (n) => partialBytes += n, cancelled: () => partialBytes > 0),
      throwsA(isA<SyncException>()),
    );

    final updated = bytes(300000, 7);
    File(p.join(music, 'Band', 'Album', '01 One.mp3')).writeAsBytesSync(updated);
    await expectLater(client.fetch(old, dest), throwsA(isA<SyncException>()));
    expect(target.readAsBytesSync(), bytes(300000, 1));

    // Interrupt a run using the stale manifest, leaving an old partial on disk.
    partialBytes = 0;
    await expectLater(
      client.fetch(old, dest, onBytes: (n) => partialBytes += n, cancelled: () => partialBytes > 0),
      throwsA(isA<SyncException>()),
    );
    client.close();
    await server.stop();
    server = FileSyncServer([music], bindAddress: InternetAddress.loopbackIPv4);
    await server.start();
    client = FileSyncClient('127.0.0.1', server.port, server.token);
    final fresh = (await client.manifest()).firstWhere((e) => e.path == old.path);
    expect(await FileSyncClient.has(dest, fresh), isFalse);
    var copiedBytes = 0;
    await client.fetch(fresh, dest, onBytes: (n) => copiedBytes += n);
    expect(copiedBytes, fresh.size);
    expect(target.readAsBytesSync(), updated);
  });

  test('a different file of the same name is never replaced', () async {
    final mine = File(p.join(dest, 'Music', 'two.flac'));
    await mine.parent.create(recursive: true);
    mine.writeAsBytesSync(bytes(77, 9));
    final e = (await client.manifest()).firstWhere((e) => e.path == 'Music/two.flac');
    expect(await FileSyncClient.has(dest, e), isFalse);
    for (var run = 0; run < 2; run++) {
      final job = SyncJob(client, dest, [e]);
      await job.run();
      expect(job.failed, 0);
    }
    expect(mine.readAsBytesSync(), bytes(77, 9));
    expect(File(p.join(dest, 'Music', 'two (2).flac')).readAsBytesSync(), bytes(5000, 2));
    expect(mine.parent.listSync(), hasLength(2));
    // Received once, it is not asked for again.
    expect(await FileSyncClient.has(dest, e), isTrue);
  });

  test('a song changed on the other device replaces the copy sync made', () async {
    final source = File(p.join(music, 'two.flac'));
    final mine = File(p.join(dest, 'Music', 'two.flac'));
    Future<void> sync() async {
      final e = (await client.manifest()).firstWhere((e) => e.path == 'Music/two.flac');
      final job = SyncJob(client, dest, [e]);
      await job.run();
      expect(job.failed, 0);
    }

    Future<void> retag(int seed) async {
      source.writeAsBytesSync(bytes(6000, seed));
      await server.stop();
      server = FileSyncServer([music], bindAddress: InternetAddress.loopbackIPv4);
      await server.start();
      client.close();
      client = FileSyncClient('127.0.0.1', server.port, server.token);
    }

    await sync();
    await retag(20);
    await sync();
    expect(mine.readAsBytesSync(), bytes(6000, 20));
    expect(mine.parent.listSync(), hasLength(1));
    // Changed here as well: then both stay.
    mine.writeAsBytesSync(bytes(80, 5));
    await retag(21);
    await sync();
    expect(mine.readAsBytesSync(), bytes(80, 5));
    expect(File(p.join(dest, 'Music', 'two (2).flac')).readAsBytesSync(), bytes(6000, 21));
  });

  test('refuses to write through a linked destination directory', () async {
    final e = (await client.manifest()).firstWhere((e) => e.path.endsWith('two.flac'));
    final outside = await Directory(p.join(tmp.path, 'outside')).create();
    await Directory(dest).create();
    await Link(p.join(dest, 'Music')).create(outside.path);
    await expectLater(client.fetch(e, dest), throwsA(isA<SyncException>()));
    expect(outside.listSync(), isEmpty);
  }, skip: Platform.isWindows ? 'Creating symlinks can require privileges on Windows' : false);

  test('disposing a running job lets it finish without notifying listeners', () async {
    final items = await client.manifest();
    final job = SyncJob(client, dest, items);
    final running = job.run();
    job.dispose();
    client.close();
    await running;
    expect(job.finished, isTrue);
    expect(job.cancelled, isTrue);
  });

  test('refuses a wrong secret and a wrong code', () async {
    final bad = FileSyncClient('127.0.0.1', server.port, (server.token + 1) & 0xFFFF);
    await expectLater(bad.manifest(), throwsA(isA<SyncException>()));
    bad.close();
    expect(FileSyncClient.fromCode('nope'), isNull);
  });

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

  test('only files from the list can be asked for', () async {
    final h = HttpClient();
    Future<int> status(String path) async {
      final r = await (await h.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'))).close();
      await r.drain<void>();
      return r.statusCode;
    }

    final k = '?k=${server.token}';
    expect(await status('/file/0$k'), 200);
    expect(await status('/file/99$k'), 404);
    expect(await status('/file/..%2F..%2Fetc%2Fpasswd$k'), 404);
    expect(await status('/file/0'), 403);
    expect(await status('/etc/passwd$k'), 404);
    h.close(force: true);
  });

  test('a file that appears under the name while one arrives is left alone', () async {
    final e = (await client.manifest()).firstWhere((e) => e.path.endsWith('two.flac'));
    final there = File(FileSyncClient.destination(dest, e));
    var made = false;
    final put = await client.fetch(e, dest, keepExisting: true, onBytes: (_) {
      if (made) return;
      made = true;
      there.writeAsStringSync('mine');
    });
    expect(there.readAsStringSync(), 'mine');
    expect(put, isNot(there.path));
    expect(put, endsWith('two (2).flac'));
    expect(File(put).lengthSync(), 5000);
  });
}

void digestCacheTests() {
  test('a second share reuses digests and still notices an edited file', () async {
    final tmp = await Directory.systemTemp.createTemp('arion_digests');
    addTearDown(() => tmp.delete(recursive: true));
    final music = Directory(p.join(tmp.path, 'Music'))..createSync();
    final song = File(p.join(music.path, 'a.mp3'))..writeAsBytesSync([1, 2, 3]);
    final cache = File(p.join(tmp.path, 'digests.json'));
    final first = FileSyncServer([music.path], bindAddress: InternetAddress.loopbackIPv4, digestCache: cache);
    await first.start();
    await first.stop();
    final saved = jsonDecode(cache.readAsStringSync()) as Map;
    expect((saved[song.path] as List).last, sha256.convert([1, 2, 3]).toString());

    // Pretend the cached digest is stale-but-matching: it must be reused…
    final st = song.statSync();
    cache.writeAsStringSync(jsonEncode({
      song.path: [3, st.modified.millisecondsSinceEpoch, st.changed.millisecondsSinceEpoch, 'f' * 64],
    }));
    final second = FileSyncServer([music.path], bindAddress: InternetAddress.loopbackIPv4, digestCache: cache);
    await second.start();
    await second.stop();
    expect((jsonDecode(cache.readAsStringSync())[song.path] as List).last, 'f' * 64);

    // …and an edited file is read again.
    song.writeAsBytesSync([9, 9, 9, 9]);
    final third = FileSyncServer([music.path], bindAddress: InternetAddress.loopbackIPv4, digestCache: cache);
    await third.start();
    await third.stop();
    expect((jsonDecode(cache.readAsStringSync())[song.path] as List).last, sha256.convert([9, 9, 9, 9]).toString());
  });

  test('an edit that keeps size and modified time is still noticed', () async {
    if (Platform.isWindows) return; // there the change time is the creation time
    final tmp = await Directory.systemTemp.createTemp('arion_digests');
    addTearDown(() => tmp.delete(recursive: true));
    final music = Directory(p.join(tmp.path, 'Music'))..createSync();
    final song = File(p.join(music.path, 'a.mp3'))..writeAsBytesSync([1, 2, 3]);
    final cache = File(p.join(tmp.path, 'digests.json'));
    final first = FileSyncServer([music.path], bindAddress: InternetAddress.loopbackIPv4, digestCache: cache);
    await first.start();
    await first.stop();
    final modified = song.lastModifiedSync();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    song.writeAsBytesSync([7, 7, 7]); // same size
    song.setLastModifiedSync(modified); // and the old modified time
    final second = FileSyncServer([music.path], bindAddress: InternetAddress.loopbackIPv4, digestCache: cache);
    await second.start();
    await second.stop();
    expect((jsonDecode(cache.readAsStringSync())[song.path] as List).last, sha256.convert([7, 7, 7]).toString());
  });
}
