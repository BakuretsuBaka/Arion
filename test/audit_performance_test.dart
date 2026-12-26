import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/links.dart';
import 'package:arion/core/remix.dart';
import 'package:arion/services/non_music_skips.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('arion-audit'));
  tearDown(() => dir.delete(recursive: true));

  test('many songs join a playlist with one notice, each once', () async {
    final user = await UserLibrary.load(directory: dir);
    final pl = user.createPlaylist('p');
    final songs = [for (var i = 0; i < 2000; i++) Track(id: 'yt:$i', title: '$i', artist: 'a', origin: TrackOrigin.youtube, uri: 'x')];
    user.addToPlaylist(pl, songs.first);
    var notices = 0;
    user.addListener(() => notices++);
    final wanted = <int>[];
    user.onWantOffline = (tracks) => wanted.add(tracks.length);
    user.setOffline(pl, true);
    notices = 0;
    wanted.clear();
    expect(await user.addSongsToPlaylist(pl, [...songs, songs[5]]), 1999);
    expect(pl.trackIds.length, 2000);
    expect(notices, 1);
    expect(wanted, [1999]);
    expect(await user.addSongsToPlaylist(pl, songs), 0);
    expect(notices, 1);
    await user.flush();
  });

  test('old skip answers are forgotten, and only so many are kept', () async {
    final now = DateTime(2026, 12, 26);
    final file = File('${dir.path}/s.json');
    Map<String, Object> entry(Duration age) => {'at': now.subtract(age).millisecondsSinceEpoch, 's': <Object>[]};
    file.writeAsStringSync(jsonEncode({
      'old00000000': entry(const Duration(days: 40)),
      for (var i = 0; i < 1100; i++) 'v${'$i'.padLeft(10, '0')}': entry(Duration(minutes: i)),
    }));
    final skips = NonMusicSkips(file, now: () => now);
    await skips.load();
    expect(skips.kept, NonMusicSkips.mostKept);
    expect(skips.known(Track(id: 'yt:v0000000000', title: 'x', artist: 'a', origin: TrackOrigin.youtube)), isNotNull);
    expect(skips.known(Track(id: 'yt:old00000000', title: 'x', artist: 'a', origin: TrackOrigin.youtube)), isNull);
  });

  test('codes that differ only in the artist are different remixes', () {
    const fx = RemixFx(speed: 1.2);
    expect(codeRemixId('yt:a', 'T', 'One', fx), isNot(codeRemixId('yt:a', 'T', 'Two', fx)));
    expect(codeRemixId('yt:a', 'T', 'One', fx), codeRemixId('yt:a', 'T', 'One', fx));
  });
}
