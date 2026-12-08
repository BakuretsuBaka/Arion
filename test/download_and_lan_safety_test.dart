import 'dart:convert';
import 'dart:io';

import 'package:arion/services/checksums.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/wrong_code_guard.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('checksums', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('arion_sums'));
    tearDown(() => dir.delete(recursive: true));

    test('reads sha256sum lists and GitHub digests', () {
      final a = 'a' * 64, b = 'B' * 64;
      final sums = '$a  yt-dlp_macos.zip\n$b *yt-dlp_win.zip\nnot a line\n';
      expect(sha256From(sums, 'yt-dlp_macos.zip'), a);
      expect(sha256From(sums, 'yt-dlp_win.zip'), b.toLowerCase());
      expect(sha256From(sums, 'yt-dlp_linux.zip'), isNull);
      expect(sha256FromGitHubDigest('sha256:$a'), a);
      expect(sha256FromGitHubDigest('md5:$a'), isNull);
      expect(sha256FromGitHubDigest('sha256:xyz'), isNull);
      expect(sha256FromGitHubDigest(null), isNull);
    });

    test('accepts only a complete, matching file', () async {
      final f = File('${dir.path}/installer');
      await f.writeAsBytes(utf8.encode('the real installer'));
      final good = sha256.convert(utf8.encode('the real installer')).toString();
      await verifyDownload(f, expectedBytes: 18, expectedSha256: good);
      await expectLater(verifyDownload(f, expectedBytes: 99, expectedSha256: good), throwsA(isA<ChecksumException>()));
      await expectLater(verifyDownload(f, expectedSha256: '0' * 64), throwsA(isA<ChecksumException>()));
    });
  });

  test('wrong Jam/sync codes lock everyone out for a while', () {
    var now = DateTime(2026);
    final guard = WrongCodeGuard(maxWrong: 3, lockout: const Duration(minutes: 1), now: () => now);
    expect(guard.admit(correct: false), isFalse);
    expect(guard.admit(correct: true), isTrue); // a typo or two is fine
    expect(guard.admit(correct: false), isFalse);
    expect(guard.admit(correct: false), isFalse); // third wrong code
    expect(guard.locked, isTrue);
    expect(guard.admit(correct: true), isFalse); // even the right code waits
    now = now.add(const Duration(seconds: 61));
    expect(guard.admit(correct: true), isTrue);
  });

  test('a playlist link that unzips to something huge is refused', () {
    final bomb = gzip.encode(List.filled(10 << 20, 32)); // 10 MB of spaces
    final link = 'arion:playlist/${base64Url.encode(bomb).replaceAll('=', '')}';
    expect(PlaylistCode.decode(link), isNull);
  });

  test('a cut-off playlist link is reported as damaged, not as "no link"', () {
    final good = PlaylistCode.encode('Mix', const []);
    final cut = good.substring(0, good.length - 6);
    expect(PlaylistCode.decode(cut), isNull);
    expect(PlaylistCode.contains(cut), isTrue);
    expect(PlaylistCode.contains('just some text'), isFalse);
  });
}
