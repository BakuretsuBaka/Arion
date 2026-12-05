import 'dart:ui';

import 'package:arion/services/lyrics.dart';
import 'package:arion/ui/widgets/color_picker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses LRC, including several timestamps on one line', () {
    final lines = Lyrics.parseLrc('[ar:Someone]\n[00:11.74] First\n[00:13.9]Second\n[01:02.345][00:20.00] Chorus\n[00:30.00]');
    expect(lines.map((l) => l.text), ['First', 'Second', 'Chorus', '', 'Chorus']);
    expect(lines.first.time, const Duration(seconds: 11, milliseconds: 740));
    expect(lines[1].time, const Duration(seconds: 13, milliseconds: 900));
    expect(lines.last.time, const Duration(minutes: 1, seconds: 2, milliseconds: 345));
  });

  test('current line follows the position', () {
    final l = Lyrics(synced: Lyrics.parseLrc('[00:10.00]a\n[00:20.00]b\n[00:30.00]c'));
    expect(l.lineAt(const Duration(seconds: 5)), -1);
    expect(l.lineAt(const Duration(seconds: 10)), 0);
    expect(l.lineAt(const Duration(seconds: 25)), 1);
    expect(l.lineAt(const Duration(minutes: 5)), 2);
  });

  test('cleans titles for matching', () {
    expect(LyricsService.cleanTitle('Paranoid (2012 Remaster)'), 'Paranoid');
    expect(LyricsService.cleanTitle('War Pigs - 2009 Remaster'), 'War Pigs');
    expect(LyricsService.cleanTitle('Song (feat. Someone)'), 'Song');
    expect(LyricsService.cleanTitle('Plain Title'), 'Plain Title');
  });

  test('picks the same-length synced version, never a different cut', () {
    final hits = [
      {'trackName': 'Paranoid', 'duration': 240.0, 'syncedLyrics': '[00:01.00]x'},
      {'trackName': 'Paranoid', 'duration': 169.0, 'syncedLyrics': '[00:01.00]y'},
      {'trackName': 'Paranoid', 'duration': 168.0, 'plainLyrics': 'z'},
    ];
    expect(LyricsService.pickBest(hits, title: 'Paranoid', seconds: 168)?['syncedLyrics'], '[00:01.00]y');
    expect(LyricsService.pickBest([hits.first], title: 'Paranoid', seconds: 168), isNull);
    expect(LyricsService.pickBest([{'trackName': 'Other', 'duration': 999.0}], title: 'Paranoid', seconds: 168), isNull);
  });

  test('hex colours', () {
    expect(parseHex('#F2A0A9'), const Color(0xFFF2A0A9));
    expect(parseHex('f2a0a9'), const Color(0xFFF2A0A9));
    expect(parseHex('#fff'), const Color(0xFFFFFFFF));
    expect(parseHex('#12345'), isNull);
    expect(parseHex('zzzzzz'), isNull);
    expect(hexOf(const Color(0xFF0A0B0C)), '#0A0B0C');
  });
}
