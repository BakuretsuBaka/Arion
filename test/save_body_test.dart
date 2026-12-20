import 'dart:async';
import 'dart:io';

import 'package:arion/services/ytdlp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('arion_body'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a download that arrives is written out', () async {
    final file = File('${dir.path}/a.zip');
    await saveBody(Stream.fromIterable([[1, 2], [3]]), file, idle: const Duration(seconds: 1));
    expect(file.readAsBytesSync(), [1, 2, 3]);
  });

  test('a server that stalls after a few bytes ends the download, and the file can be removed', () async {
    final file = File('${dir.path}/b.zip');
    final stalled = StreamController<List<int>>()..add([1, 2, 3]);
    addTearDown(stalled.close);
    final started = DateTime.now();
    await expectLater(saveBody(stalled.stream, file, idle: const Duration(milliseconds: 200)), throwsA(isA<TimeoutException>()));
    expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 3)));
    file.deleteSync();
  });
}
