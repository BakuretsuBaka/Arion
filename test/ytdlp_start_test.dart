import 'dart:io';

import 'package:arion/services/ytdlp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('on iPhone, yt-dlp is started with the app, also when no update check is due', () async {
    SharedPreferences.setMockInitialValues({'ytdlp.version': '1.0', 'ytdlp.checked': DateTime.now().toIso8601String()});
    final dir = await Directory.systemTemp.createTemp('arion_ytdlp');
    addTearDown(() => dir.delete(recursive: true));
    for (final name in ['yt-dlp_macos', 'yt-dlp_linux', 'yt-dlp.exe']) {
      File(p.join(dir.path, 'yt-dlp', name)).createSync(recursive: true);
    }
    final ytdlp = YtDlp(supportDir: () async => dir, startEarly: true);
    await ytdlp.update();
    await ytdlp.ensureReady();
    expect(ytdlp.status, '1.0');

    final other = YtDlp(supportDir: () async => dir, startEarly: false);
    await other.update();
    expect(other.status, 'Not installed yet');
  });

  test('on iPhone, YouTube is asked the quick way first and as usual when that fails', () async {
    final dir = await Directory.systemTemp.createTemp('arion_ytdlp');
    addTearDown(() => dir.delete(recursive: true));
    final calls = <List<String>>[];
    var quickFails = false;
    final ytdlp = _Recorded(calls, () => quickFails, dir);

    await ytdlp.stream('https://music.youtube.com/watch?v=aaaaaaaaaaa');
    expect(calls.single, contains('--extractor-args'));

    calls.clear();
    quickFails = true;
    await ytdlp.stream('https://music.youtube.com/watch?v=aaaaaaaaaaa');
    expect(calls, hasLength(2));
    expect(calls.last, isNot(contains('--extractor-args')));

    calls.clear();
    await ytdlp.stream('https://soundcloud.com/someone/song');
    expect(calls.single, isNot(contains('--extractor-args')));
  });
}

class _Recorded extends YtDlp {
  _Recorded(this.calls, this.quickFails, Directory dir) : super(supportDir: () async => dir, startEarly: true);
  final List<List<String>> calls;
  final bool Function() quickFails;

  @override
  Future<String> run(List<String> args) async {
    calls.add(args);
    if (quickFails() && args.contains('--extractor-args')) throw YtDlpException('no formats');
    return '{"url": "https://example.com/a.m4a", "ext": "m4a"}';
  }
}
