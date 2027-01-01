import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/auto_backup.dart';
import 'package:arion/services/downloads.dart' show canWriteTo;
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/settings_file.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Directory _folder() {
  final dir = Directory.systemTemp.createTempSync('arion_saved');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

Track _song(String id) => Track(id: id, title: id, origin: TrackOrigin.saavn, uri: 'https://example.invalid/$id.mp3');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a settings file cut off half way is replaced by the last good one', () async {
    final dir = _folder(), file = File(p.join(dir.path, 'shared_preferences.json'));
    expect(await checkSettingsFile(dir), isTrue);
    file.writeAsStringSync('{"flutter.a": 1}');
    expect(await checkSettingsFile(dir), isTrue);
    for (final broken in ['{"flutter.a": 1, "flut', '']) {
      file.writeAsStringSync(broken);
      expect(await checkSettingsFile(dir), isFalse);
      expect(file.readAsStringSync(), '{"flutter.a": 1}');
    }
    // None to put back: it starts without any.
    File('${file.path}.good').deleteSync();
    file.writeAsStringSync('{');
    expect(await checkSettingsFile(dir), isFalse);
    expect(file.existsSync(), isFalse);
  });

  test('unreadable listening history and podcasts are set aside, not overwritten', () async {
    final dir = _folder();
    for (final name in ['history.json', 'podcasts.json', 'library-history.json']) {
      File(p.join(dir.path, name)).writeAsStringSync('{"plays": [');
    }
    await ListeningHistory.load(File(p.join(dir.path, 'history.json')));
    await PodcastLibrary.load(dir);
    await UserLibrary.load(directory: dir);
    expect([for (final f in dir.listSync()) if (f.path.endsWith('.damaged.json')) (f as File).readAsStringSync()], List.filled(3, '{"plays": ['));
  });

  test('a library that can’t be read says so once, with where the old file is', () async {
    final dir = _folder();
    File(p.join(dir.path, 'library.json')).writeAsStringSync('{"tracks": {');
    final user = await UserLibrary.load(directory: dir);
    expect(user.damaged, isTrue);
    expect(File(user.damagedCopy!).readAsStringSync(), '{"tracks": {');
    await user.flush();
    expect((await UserLibrary.load(directory: dir)).damaged, isFalse);
  });

  test('downloads on a missing drive stay, also when it isn’t the download folder any more', () async {
    final dir = _folder();
    final path = Platform.isWindows ? r'Q:\Music\a.mp3' : '/mnt/arion-test-drive/a.mp3';
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'version': 1,
      'tracks': {'a': _song('a').toJson(), 'b': _song('b').toJson()},
      'downloads': {'a': path, 'b': p.join(dir.path, 'gone.mp3')},
    }));
    final user = await UserLibrary.load(directory: dir, downloadFolder: dir.path);
    user.like(_song('a'));
    await user.flush();
    final saved = jsonDecode(File(p.join(dir.path, 'library.json')).readAsStringSync()) as Map;
    expect(saved['downloads'], {'a': path});
  });

  test('a run of far smaller backups never pushes out the last full one', () async {
    final dir = _folder();
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance())..autoBackupFolder = dir.path;
    var day = DateTime(2027);
    var size = 5000, n = 0;
    final backup = AutoBackup(settings, () async => {'n': n++, 'library': 'x' * size}, now: () => day);
    addTearDown(backup.dispose);
    Future<void> days(int count) async {
      for (var i = 0; i < count; i++) {
        expect(await backup.run(), isTrue);
        day = day.add(const Duration(days: 1));
      }
    }

    List<int> sizes() => [for (final f in dir.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path))) f.lengthSync()];
    await days(9);
    expect(sizes(), hasLength(AutoBackup.keep));
    size = 10;
    await days(12);
    expect(sizes(), hasLength(AutoBackup.keep + 1));
    expect(sizes().first, greaterThan(5000));
    size = 5000;
    await days(9);
    expect(sizes(), hasLength(AutoBackup.keep));
  });

  test('an imported playlist keeps when its songs were added', () async {
    final user = await UserLibrary.load(directory: _folder());
    addTearDown(user.flush);
    final pl = user.createPlaylist('x', tracks: [_song('a'), _song('b')], at: {'a': DateTime(2020)});
    expect(pl.addedAt('a'), DateTime(2020));
    expect(pl.addedAt('b')!.year, greaterThan(2020));
  });

  test('whether a folder can be written to', () async {
    final dir = _folder();
    expect(await canWriteTo(dir.path), isTrue);
    expect(dir.listSync(), isEmpty);
    expect(await canWriteTo(p.join(dir.path, 'missing')), isFalse);
  });
}
