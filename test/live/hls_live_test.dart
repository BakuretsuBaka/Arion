// Hits the real services. Run with: flutter test test/live --run-skipped
@Tags(['live'])
library;

import 'dart:io';

import 'package:arion/services/hls.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('joins a SoundCloud HLS stream into one MP4 file', () async {
    final yt = '${Platform.environment['HOME']}/Library/Application Support/io.github.bakuretsubaka.arion/yt-dlp/yt-dlp_macos';
    if (!File(yt).existsSync()) return markTestSkipped('yt-dlp not installed');
    final r = await Process.run(yt, ['-q', '--no-warnings', '-f', 'ba', '-g', 'scsearch1:SASAGEYO Hardtekk v2']);
    final url = '${r.stdout}'.trim().split('\n').last;
    expect(HlsFlattener.isHls(url), isTrue);
    final dir = Directory.systemTemp.createTempSync('hls');
    final sw = Stopwatch()..start();
    final path = await HlsFlattener(dir).flatten(url);
    final bytes = File(path).readAsBytesSync();
    // ignore: avoid_print
    print('${bytes.length} bytes in ${sw.elapsedMilliseconds} ms -> $path');
    expect(String.fromCharCodes(bytes.sublist(4, 8)), 'ftyp');
    expect(bytes.length, greaterThan(500000));
  }, timeout: const Timeout(Duration(minutes: 1)));
}
