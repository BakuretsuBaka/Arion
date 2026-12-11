import 'package:arion/services/open_files.dart';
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
}
