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
}
