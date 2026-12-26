import 'dart:convert';
import 'dart:io';

import 'package:arion/services/auto_backup.dart';
import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('once a day, only changes, the last seven', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_backup');
    addTearDown(() => dir.delete(recursive: true));
    File(p.join(dir.path, 'arion-backup-2020-01-01.json')).writeAsStringSync('mine');
    var now = DateTime(2026, 3, 1, 12), content = 0;
    final backup = AutoBackup(settings, () async => {'n': content}, now: () => now);
    List<String> files() => [for (final f in dir.listSync()) p.basename(f.path)]..sort();

    await backup.run();
    expect(files(), hasLength(1), reason: 'off until a folder is picked');
    settings.autoBackupFolder = dir.path;
    await backup.run();
    expect(files(), contains('arion-auto-backup-2026-03-01-${settings.backupTag}.json'));
    // Same day, then a day later without changes.
    content = 1;
    await backup.run();
    content = 0;
    now = now.add(const Duration(days: 1));
    await backup.run();
    expect(files(), hasLength(2));
    for (var i = 0; i < 9; i++) {
      content = 10 + i;
      now = now.add(const Duration(days: 1));
      await backup.run();
    }
    expect(files(), hasLength(AutoBackup.keep + 1));
    expect(files().first, 'arion-auto-backup-2026-03-05-${settings.backupTag}.json');
    expect(files(), contains('arion-backup-2020-01-01.json'));
    expect(jsonDecode(File(p.join(dir.path, 'arion-auto-backup-2026-03-11-${settings.backupTag}.json')).readAsStringSync())['n'], 18);

    settings.autoBackupFolder = p.join(dir.path, 'missing');
    expect(await backup.run(force: true), isFalse);
    expect(backup.failed, isTrue);
  });

  test('another device’s backup in the folder doesn’t stand in for yours', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = await Directory.systemTemp.createTemp('arion_backup');
    addTearDown(() => dir.delete(recursive: true));
    settings.autoBackupFolder = dir.path;
    var now = DateTime(2026, 3, 1, 12);
    final backup = AutoBackup(settings, () async => {'n': 1}, now: () => now);
    await backup.run();
    final mine = File(p.join(dir.path, 'arion-auto-backup-2026-03-01-${settings.backupTag}.json'));
    mine.renameSync(p.join(dir.path, 'arion-auto-backup-2026-03-01-zzzz.json'));
    now = now.add(const Duration(days: 1));
    await backup.run();
    expect(File(p.join(dir.path, 'arion-auto-backup-2026-03-02-${settings.backupTag}.json')).existsSync(), isTrue);
  });
}
