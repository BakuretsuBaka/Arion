import 'dart:io';

import 'package:arion/services/music_app.dart';
import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('downloads go into the folder Music watches, once each', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final home = await Directory.systemTemp.createTemp('arion_music');
    addTearDown(() => home.delete(recursive: true));
    String file(String name) => (File(p.join(home.path, name))..writeAsStringSync(name)).path;
    final songs = [('a', file('One.mp3')), ('b', file('Two.mp4')), ('c', file('Three.flac'))];
    final music = MusicApp(settings, home: home.path, clone: (_, _) async => false);
    expect(music.folder, isNull);
    expect(await music.add(songs), 0);

    final inbox = Directory(p.join(home.path, 'Music', 'Music', 'Media.localized', 'Automatically Add to Music.localized'))
      ..createSync(recursive: true);
    expect(await music.add(songs), 2);
    expect([for (final f in inbox.listSync()) p.basename(f.path)]..sort(), ['One.mp3', 'Two.m4a']);
    // Music takes the files away; they aren't handed over again.
    for (final f in inbox.listSync()) {
      f.deleteSync();
    }
    expect(await music.add(songs), 0);
    expect(File(songs.first.$2).existsSync(), isTrue);
  });
}
