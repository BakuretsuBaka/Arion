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
}
