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
    expect(prefs.getString('ios.home'), after);
  });
}
