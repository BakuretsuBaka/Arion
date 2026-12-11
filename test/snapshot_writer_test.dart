import 'dart:io';

import 'package:arion/services/snapshot_writer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('snapshot writes and removal finish in request order', () async {
    final dir = Directory.systemTemp.createTempSync('arion-snapshot');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/snapshot.json');
    final writer = SnapshotWriter();

    await Future.wait([
      writer.save(file, '{"version":1}'),
      writer.save(file, '{"version":2}'),
    ]);
    expect(await file.readAsString(), '{"version":2}');
    expect(File('${file.path}.tmp').existsSync(), isFalse);

    await Future.wait([
      writer.save(file, '{"version":3}'),
      writer.remove(file),
    ]);
    expect(await file.exists(), isFalse);
  });
  test('large JSON snapshots round trip and retain write order', () async {
    final dir = Directory.systemTemp.createTempSync('arion-json-snapshot');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/snapshot.json');
    final writer = SnapshotWriter();
    final content = List.filled(
      2000,
      'synthetic music library entry for persistence',
    );

    await Future.wait([
      writer.saveJson(file, {'list': <String>[]}),
      writer.saveJson(file, {'list': content}, background: true),
    ]);
    expect((await readJsonMap(file))['list'], content);
  });

  test('a write that failed is not reported as saved', () async {
    final dir = Directory.systemTemp.createTempSync('arion-snapshot');
    addTearDown(() => dir.deleteSync(recursive: true));
    final blocker = File('${dir.path}/folder')..writeAsStringSync('a file where a folder should be');
    final file = File('${blocker.path}/library.json');
    final writer = SnapshotWriter();
    await writer.save(file, '{}');
    expect(writer.healthy, isFalse);
    blocker.deleteSync();
    await writer.save(file, '{}');
    expect(writer.healthy, isTrue);
    expect(file.existsSync(), isTrue);
  });
}
