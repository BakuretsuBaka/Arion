import 'dart:io';

import 'package:arion/services/open_files.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('audioFilePathFromLink', () {
    test('reads the file: links Finder sends', () {
      expect(
        audioFilePathFromLink(
          'file:///Users/me/Music/My%20Song.mp3',
          windows: false,
        ),
        '/Users/me/Music/My Song.mp3',
      );
    });

    test('accepts plain paths', () {
      expect(
        audioFilePathFromLink('/home/me/music/a.FLAC', windows: false),
        '/home/me/music/a.FLAC',
      );
    });

    test('rebuilds a Windows path that went through Uri', () {
      // app_links parses the path, which lower-cases the drive letter and
      // escapes the backslashes.
      final mangled = Uri.parse(r'C:\Music\My Song.mp3').toString();
      expect(
        audioFilePathFromLink(mangled, windows: true),
        r'C:\Music\My Song.mp3',
      );
      expect(
        audioFilePathFromLink(r'D:\a\b.opus', windows: true),
        r'D:\a\b.opus',
      );
    });

    test('keeps a percent sign in a Windows file name', () {
      expect(audioFilePathFromLink(r'C:\Music\100% Pure.mp3', windows: true), r'C:\Music\100% Pure.mp3');
      expect(audioFilePathFromLink(r'C:\Music\Mix%20One.mp3', windows: true), r'C:\Music\Mix%20One.mp3');
      expect(audioFilePathFromLink('C:/Music/100%.mp3', windows: true), r'C:\Music\100%.mp3');
    });

    test('reads what a running Arion is sent on Windows', () {
      expect(audioFilePathFromLink('file:///C:/Music/100%25%20Pure%20%C3%BC%23.mp3', windows: true), r'C:\Music\100% Pure ü#.mp3');
      expect(audioFilePathFromLink('file://nas/music/a%20b.mp3', windows: true), r'\\nas\music\a b.mp3');
    });

    test('accepts a network share, on Windows only', () {
      expect(audioFilePathFromLink(r'\\nas\music\a.mp3', windows: true), r'\\nas\music\a.mp3');
      expect(audioFilePathFromLink(r'\\nas\music\a.mp3', windows: false), isNull);
    });

    test('ignores everything that is not an audio file', () {
      for (final text in [
        'https://music.youtube.com/watch?v=abc',
        'arion://playlist/xyz',
        '/home/me/notes.txt',
        r'C:\Docs\report.pdf',
        'file:///Users/me/movie.mkv',
        '',
        'not a path',
      ]) {
        expect(audioFilePathFromLink(text, windows: false), isNull, reason: text);
      }
    });
  });

  test('content links are told apart from files', () {
    expect(isContentLink('content://media/external/audio/media/42'), isTrue);
    expect(isContentLink('file:///a.mp3'), isFalse);
  });

  test('only audio files are taken from the command line', () {
    expect(
      audioFilesFromArguments(['--flag', '/music/a.mp3', '/x/y.txt', '/m/b.m4a']),
      ['/music/a.mp3', '/m/b.m4a'],
    );
  });

  test('a file named without its folder is found, one that is not there is not', () {
    final file = File('open_files_test_$pid.mp3')..writeAsBytesSync([0]);
    addTearDown(file.deleteSync);
    expect(audioFilesFromArguments([file.path, 'missing.mp3', 'https://example.com/a.mp3']), [file.absolute.path]);
  });

  test('of the copies of opened files, those in use and the newest stay', () async {
    final dir = Directory.systemTemp.createTempSync('arion_opened');
    addTearDown(() => dir.deleteSync(recursive: true));
    String copy(int i) => '${dir.path}/opened/$i/song.mp3';
    for (var i = 0; i < 6; i++) {
      File(copy(i)).createSync(recursive: true);
      await Process.run('touch', ['-d', '2026-01-0${i + 1}', '${dir.path}/opened/$i']);
    }
    await tidyOpenedFiles(copy(5), keep: (path) => path == copy(0), spare: 2);
    expect([for (var i = 0; i < 6; i++) if (File(copy(i)).existsSync()) i], [0, 4, 5]);
    // Never any other folder.
    await tidyOpenedFiles('${dir.path}/opened/5/more/x.mp3', keep: (_) => false, spare: 0);
    expect(File(copy(5)).existsSync(), isTrue);
  }, skip: Platform.isWindows);

  test('files handed over before and after Dart listens all arrive', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('arion/openfile');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'take' ? ['/m/a b.mp3'] : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final opened = <List<String>>[];
    await listenForOpenedFiles((links) async => opened.add(links));
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('opened', ['/m/c.mp3', '/m/d.mp3'])),
      (_) {},
    );
    expect(opened, [
      ['file:///m/a%20b.mp3'],
      ['file:///m/c.mp3', 'file:///m/d.mp3'],
    ]);
  });
}
