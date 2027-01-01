import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/ui/lyrics_view.dart';
import 'package:arion/ui/widgets/color_picker.dart';
import 'package:flutter/material.dart' show ColorScheme;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads sidecar and embedded lyrics offline for the selected file', () async {
    final dir = await Directory.systemTemp.createTemp('arion_local_lyrics');
    addTearDown(() => dir.delete(recursive: true));
    const fixture = 'ZkxhQwAAACIJAAkAAAANAAANBWIg8AAACJ1Rbz+oPZd9RMBQ4p5aHzQQhAAARAwAAABMYXZmNjEuNy4xMDMCAAAAFAAAAExZUklDUz1FbWJlZGRlZCBsaW5lFAAAAGVuY29kZXI9TGF2ZjYxLjcuMTAz//h2CAAInCQAAADOnQ==';
    final audio = File('${dir.path}/a.flac')..writeAsBytesSync(base64Decode(fixture));
    final copy = File('${dir.path}/b.flac')..writeAsBytesSync(base64Decode(fixture));
    File('${dir.path}/a.lrc').writeAsStringSync('[00:01.25]Sidecar line');
    final track = Track(
      id: 'yt:lyrics', title: 'Song', origin: TrackOrigin.youtube, uri: 'ytdlp:lyrics',
    );
    final service = LyricsService(dir: () async => dir)..offline = true;
    addTearDown(service.dispose);
    final selected = track.copyWith(openedFile: audio.path);
    final other = track.copyWith(openedFile: copy.path);
    expect((await service.get(selected))?.synced?.single.text, 'Sidecar line');
    expect((await service.get(other))?.plain, 'Embedded line');
    expect(service.cached(selected)?.synced?.single.time, const Duration(milliseconds: 1250));
  });

  test('lyrics brought later show where none were found, and a stand-in’s choice moves to its file', () async {
    final dir = await Directory.systemTemp.createTemp('arion_brought_lyrics');
    addTearDown(() => dir.delete(recursive: true));
    final track = Track(id: 'saavn:made-up', title: 'Song', origin: TrackOrigin.saavn, uri: 'https://a.invalid/s');
    final service = LyricsService(dir: () async => dir)..offline = true;
    addTearDown(service.dispose);
    expect(await service.get(track), isNull);
    expect(service.knownMissing(track), isTrue);
    await service.takeChoices({
      track.id: {'lyrics': {'plain': 'made up'}, 'shift': 500},
    });
    expect(service.knownMissing(track), isFalse);
    expect((await service.get(track))?.plain, 'made up');
    await service.moveChoice(track.id, 'local:/made/up.mp3', alias: true);
    expect(service.choices((id) => id).keys, ['local:/made/up.mp3']);
  });

  test('parses LRC, including several timestamps on one line', () {
    final lines = Lyrics.parseLrc('[ar:Someone]\n[00:11.74] First\n[00:13.9]Second\n[01:02.345][00:20.00] Chorus\n[00:30.00]');
    expect(lines.map((l) => l.text), ['First', 'Second', 'Chorus', '', 'Chorus']);
    expect(lines.first.time, const Duration(seconds: 11, milliseconds: 740));
    expect(lines[1].time, const Duration(seconds: 13, milliseconds: 900));
    expect(lines.last.time, const Duration(minutes: 1, seconds: 2, milliseconds: 345));
  });

  test('times within a line, for each word, are not shown as its text', () {
    final lines = Lyrics.parseLrc('[00:11.74]<00:11.74> Slow <00:12.10> tide <00:12.90>\n[00:13.90]I <3 you');
    expect(lines.map((l) => l.text), ['Slow tide', 'I <3 you']);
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

  test('the current lyric line is exactly the accent colour', () {
    const red = Color(0xFFD10200);
    const grey = Color(0xFF242424);
    final scheme = const ColorScheme.dark().copyWith(primary: red, surface: const Color(0xFF121212));
    expect(lyricColor(scheme, 3, 3, background: grey), red);
    expect(lyricColor(scheme, 3, 3), red);
    // A near-black accent would vanish, so it's lightened.
    final dark = scheme.copyWith(primary: const Color(0xFF1A1A1A));
    expect(lyricColor(dark, 3, 3, background: grey), isNot(const Color(0xFF1A1A1A)));
  });
}
