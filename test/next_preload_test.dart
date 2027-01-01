import 'dart:async';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/next_preload.dart';
import 'package:flutter_test/flutter_test.dart';

Track _song(String id) => Track(id: id, title: id, origin: TrackOrigin.saavn, uri: 'https://example.invalid/$id');

void main() {
  late Directory temp;
  setUp(() async => temp = await Directory.systemTemp.createTemp('arion_preload'));
  tearDown(() => temp.delete(recursive: true));

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 200));

  test('the next song is fetched, and only it and the current one are kept', () async {
    final ready = <String>[];
    final preload = NextPreload(
      (track, folder, _) => File('${folder.path}/audio.mp3').writeAsString(track.id),
      () async => Directory('${temp.path}/next'),
      delay: Duration.zero,
    )..onReady = ready.add;
    preload.want(_song('b'), id: 'b', current: 'a');
    await settle();
    expect(ready, ['b']);
    final b = preload.fileFor('b')!;
    // b plays now, c comes next.
    preload.want(_song('c'), id: 'c', current: 'b');
    await settle();
    expect(File(b).existsSync(), isTrue);
    expect(preload.fileFor('c'), isNotNull);
    preload.want(null, current: 'c');
    await settle();
    expect(File(b).existsSync(), isFalse);
    expect(preload.fileFor('c'), isNotNull);
    preload.dispose();
  });

  test('nothing is fetched where the network is to be spared, and a failure leaves no file', () async {
    var asked = 0;
    final spared = NextPreload((_, _, _) async => throw StateError('${asked++}'), () async => Directory('${temp.path}/a'),
        allowed: () async => false, delay: Duration.zero);
    spared.want(_song('b'), id: 'b');
    await settle();
    expect(asked, 0);
    final failing = NextPreload((_, _, _) async => throw StateError('${asked++}'), () async => Directory('${temp.path}/b'), delay: Duration.zero);
    failing.want(_song('b'), id: 'b');
    await settle();
    expect([asked, failing.fileFor('b')], [1, null]);
  });

  test('a nested file goes with its whole folder, and a spared network is asked again', () async {
    var allowed = false;
    final preload = NextPreload((track, folder, _) async {
      final inner = await Directory('${folder.path}/explicit/flac').create(recursive: true);
      return File('${inner.path}/audio.flac').writeAsString(track.id);
    }, () async => Directory('${temp.path}/next'), allowed: () async => allowed, delay: Duration.zero);
    preload.want(_song('b'), id: 'b');
    await settle();
    expect(preload.fileFor('b'), isNull);
    // Back on Wi-Fi.
    allowed = true;
    preload.want(_song('b'), id: 'b');
    await settle();
    expect(preload.fileFor('b'), isNotNull);
    preload.want(null);
    await settle();
    expect(Directory('${temp.path}/next').listSync(), isEmpty);
    preload.dispose();
  });

  test('several songs are fetched one after another, the soonest first', () async {
    final started = <String>[];
    final gates = <String, Completer<void>>{};
    final cancelled = <String>[];
    final preload = NextPreload((track, folder, cancellation) async {
      started.add(track.id);
      final gate = gates[track.id] = Completer<void>();
      await Future.any([gate.future, cancellation.signal]);
      if (cancellation.isCancelled) {
        cancelled.add(track.id);
        throw StateError('cancelled');
      }
      if (track.id == 'c') throw StateError('no');
      return File('${folder.path}/audio.mp3').writeAsString(track.id);
    }, () async => Directory('${temp.path}/next'), delay: Duration.zero);
    void want(String ids, String current) => preload.wantAll([for (final id in ids.split('')) if (id.isNotEmpty) (id: id, track: _song(id))], current: current);

    want('bcde', 'a');
    await settle();
    expect(started, ['b']);
    gates['b']!.complete();
    await settle();
    // One that fails doesn't hold up the others, and isn't tried again.
    gates['c']!.complete();
    await settle();
    expect(started, ['b', 'c', 'd']);
    // On to the next song: what is being fetched goes on.
    want('cdef', 'b');
    await settle();
    expect(started, ['b', 'c', 'd']);
    expect(cancelled, isEmpty);
    // A song put in front goes first.
    want('xcde', 'b');
    // A slow machine can take longer than [settle] to clear the cancelled one.
    for (var i = 0; i < 100 && started.length < 4; i++) {
      await settle();
    }
    expect(cancelled, ['d']);
    expect(started, ['b', 'c', 'd', 'x']);
    gates['x']!.complete();
    await settle();
    expect(started.last, 'd');
    gates['d']!.complete();
    await settle();
    gates['e']!.complete();
    await settle();
    expect([for (final id in 'bcdex'.split('')) preload.fileFor(id) != null], [true, false, true, true, true]);
    want('', 'x');
    await settle();
    expect([for (final id in 'bdex'.split('')) preload.fileFor(id) != null], [false, false, false, true]);
    preload.dispose();
  });

  test('clearing the cache deletes what is loaded ahead, except what is in use', () async {
    final preload = NextPreload((track, folder, _) => File('${folder.path}/audio.mp3').writeAsString('12345'),
        () async => Directory('${temp.path}/next'), delay: Duration.zero);
    preload.wantAll([for (final id in ['b', 'c']) (id: id, track: _song(id))], current: 'a');
    await settle();
    expect(await preload.size(), 10);
    preload.clear(inUse: {'b'});
    await settle();
    expect([preload.fileFor('b') != null, preload.fileFor('c'), await preload.size()], [true, null, 5]);
    preload.dispose();
  });
}
