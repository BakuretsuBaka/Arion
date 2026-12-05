// Downloads yt-dlp and uses it for real. Run with: flutter test test/live --run-skipped
@Tags(['live'])
library;

import 'dart:io';

import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory dir;
  late YtDlp ytdlp;
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('arion-ytdlp');
    ytdlp = YtDlp(supportDir: () async => dir);
  });
  tearDownAll(() => dir.deleteSync(recursive: true));

  test('installs, streams and downloads YouTube Music', () async {
    await ytdlp.ensureReady();
    expect(ytdlp.version, isNotNull);
    final s = await ytdlp.stream('https://music.youtube.com/watch?v=FGBhQbmPwH8');
    expect(s.url, contains('googlevideo.com'));
    final head = await httpClient.get(Uri.parse(s.url), headers: {...?s.headers, 'Range': 'bytes=0-1023'});
    expect(head.statusCode, anyOf(200, 206));
    final out = Directory('${dir.path}/out')..createSync();
    final path = await ytdlp.download('https://music.youtube.com/watch?v=FGBhQbmPwH8', out.path, 'Daft Punk - One More Time');
    expect(File(path).lengthSync(), greaterThan(1000000));
    // ignore: avoid_print
    print('yt-dlp ${ytdlp.version}: $path (${File(path).lengthSync()} bytes)');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('soundcloud search + stream', () async {
    final r = await SoundCloudSource(ytdlp).search('believer remix');
    expect(r, isNotEmpty);
    final t = r.first.track!;
    final s = await ytdlp.stream(t.uri!.substring('ytdlp:'.length));
    expect(s.url, startsWith('https://'));
    // ignore: avoid_print
    print('sc: ${r.length} • ${t.title} — ${t.artist} ${t.duration} → ${s.ext}');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
