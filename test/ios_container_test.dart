import 'dart:convert';
import 'dart:io';

import 'package:arion/services/ios_container.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('saved paths follow the app when iOS moves its folder', () async {
    const before = '/var/mobile/Containers/Data/Application/OLD', after = '/var/mobile/Containers/Data/Application/NEW';
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('arion_ios');
    addTearDown(() => dir.delete(recursive: true));

    // The first start only notes where the app is.
    await followIosContainer(home: before, support: dir, prefs: prefs);
    await prefs.setString('downloadFolder', '$before/Documents/Music/Arion');
    await prefs.setStringList('libraryFolders', ['$before/Documents/Music', '/elsewhere']);
    final library = File(p.join(dir.path, 'library.json'))..writeAsStringSync(jsonEncode({'downloads': {'a': '$before/Documents/a.m4a'}}));

    await followIosContainer(home: after, support: dir, prefs: prefs);
    expect((jsonDecode(library.readAsStringSync()) as Map)['downloads'], {'a': '$after/Documents/a.m4a'});
    expect(prefs.getString('downloadFolder'), '$after/Documents/Music/Arion');
    expect(prefs.getStringList('libraryFolders'), ['$after/Documents/Music', '/elsewhere']);
    expect(prefs.getString('ios.container'), after);
  });

  test('paths saved without the app’s folder are put into it', () async {
    const home = '/var/mobile/Containers/Data/Application/A';
    SharedPreferences.setMockInitialValues({'ios.home': '', 'downloadFolder': './Documents/Music/Arion'});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('arion_ios');
    addTearDown(() => dir.delete(recursive: true));
    final record = File(p.join(dir.path, 'job.json'))..writeAsStringSync(jsonEncode({'folder': '/Documents/Music/Arion', 'title': 'a/Documents/b'}));

    await followIosContainer(home: home, support: dir, prefs: prefs);
    expect(jsonDecode(record.readAsStringSync()), {'folder': '$home/Documents/Music/Arion', 'title': 'a/Documents/b'});
    expect(prefs.getString('downloadFolder'), '$home/Documents/Music/Arion');
    expect(prefs.getString('ios.container'), home);
    expect(prefs.getString('ios.home'), isNull);
  });

  test('playlist covers come back after an update that left their paths behind', () async {
    const apps = '/var/mobile/Containers/Data/Application';
    const home = '$apps/NEW';
    // The last build noted the new folder but rewrote nothing.
    SharedPreferences.setMockInitialValues({'ios.home': home});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('arion_ios');
    addTearDown(() => dir.delete(recursive: true));
    const cover = 'Library/Application Support/playlist_covers/a.jpg';
    final library = File(p.join(dir.path, 'library.json'))
      ..writeAsStringSync(jsonEncode({
        'covers': ['$apps/OLD/$cover', '/private$apps/OLDER/$cover', '$home/$cover', '/elsewhere/a.jpg'],
      }));

    await followIosContainer(home: home, support: dir, prefs: prefs);
    expect((jsonDecode(library.readAsStringSync()) as Map)['covers'], ['$home/$cover', '$home/$cover', '$home/$cover', '/elsewhere/a.jpg']);
  });

  test('a file that couldn’t be written is rewritten at the next start', () async {
    const apps = '/var/mobile/Containers/Data/Application';
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('arion_ios');
    addTearDown(() => dir.delete(recursive: true));
    final library = File(p.join(dir.path, 'library.json'))..writeAsStringSync(jsonEncode(['$apps/OLD/a.jpg']));
    // In the way of the rewrite, as a full disk would be.
    final blocker = Directory('${library.path}.moving')..createSync();

    final relocate = await followIosContainer(home: '$apps/NEW', support: dir, prefs: prefs);
    expect(prefs.getString('ios.container'), isNull);
    // What is read before the next start is read from where it is now.
    expect(relocate!('$apps/OLD/a.jpg'), '$apps/NEW/a.jpg');

    blocker.deleteSync();
    await followIosContainer(home: '$apps/NEW', support: dir, prefs: prefs);
    expect(jsonDecode(library.readAsStringSync()), ['$apps/NEW/a.jpg']);
    expect(prefs.getString('ios.container'), '$apps/NEW');
  });
}
