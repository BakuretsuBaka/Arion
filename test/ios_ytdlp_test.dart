import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Stands in for yt-dlp: prints its arguments, or waits to be cancelled.
const _ytDlp = r'''
import time
class version: __version__ = '2026.1.1'
def main(args):
    if 'wait' in args:
        print('started')
        while True: time.sleep(0.01)
    print(' '.join(args[3:]))
''';

const _script = r'''
import json, sys, threading, time
sys.path[:0] = sys.argv[1:3]
import arion_ytdlp as a
def run(*args, **more): return json.loads(a.handle('run', json.dumps({'args': args, 'cache': 'c', **more})))
answers = [run('plain'), run('playing', processId='1')]
waiting = []
thread = threading.Thread(target=lambda: waiting.append(run('wait', processId='2')))
thread.start()
for _ in range(200):
    if '2' in a._calls: break
    time.sleep(0.01)
time.sleep(0.1)
cancel = json.loads(a.handle('cancel', json.dumps({'processId': '2'})))
thread.join(10)
sys.__stdout__.write(json.dumps([*answers, cancel, *waiting, len(a._calls)]))
''';

void main() {
  final python = !Platform.isWindows && Process.runSync('which', ['python3']).exitCode == 0;

  test('on iPhone yt-dlp runs with and without an id, and can be cancelled', () async {
    final folder = Directory.systemTemp.createTempSync('arion-ios-ytdlp');
    addTearDown(() => folder.deleteSync(recursive: true));
    File('${folder.path}/yt_dlp.py').writeAsStringSync(_ytDlp);
    final script = File('${folder.path}/check.py')..writeAsStringSync(_script);
    final done = await Process.run('python3', ['-B', script.path, folder.path, 'ios/python/app']);
    expect(done.exitCode, 0, reason: '${done.stderr}');
    expect(jsonDecode('${done.stdout}'), [
      {'value': 'plain\n'},
      {'value': 'playing\n'},
      {'value': null},
      {'error': 'ERROR: Request cancelled'},
      0,
    ]);
  }, skip: !python);
}
