import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/lyrics_draft.dart';
import 'package:arion/services/lyrics_publish.dart';
import 'package:arion/services/settings.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const wordFile = '''
lines:
  - text: Hello again
    start_ms: 1234
    words:
      - text: 'Hello '
        start_ms: 1234
      - text: again
        start_ms: 1500
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('editor is on by default, stays off on this device once switched off, and does not sync that', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    addTearDown(settings.dispose);
    expect(settings.lyricsEditor, isTrue);
    settings.lyricsEditor = false;
    final restored = SettingsService(prefs);
    addTearDown(restored.dispose);
    expect(restored.lyricsEditor, isFalse);
    expect(restored.forSync.containsKey('setting:lyricsEditor'), isFalse);
  });

  test('line edits keep timings, insertions do not invent times, and zero is a valid timestamp', () {
    final draft = LyricsDraft(Lyrics(synced: Lyrics.parseLrc('[00:00.000]First\n[00:02.345]Second')));
    draft.replaceText('Corrected first\nSecond');
    expect(draft.lines.first.time, Duration.zero);
    expect(draft.lines.last.time, const Duration(milliseconds: 2345));
    draft.replaceText('Corrected first\nNew line\nSecond');
    expect(draft.lines[1].time, isNull);
    expect(draft.lines.last.time, const Duration(milliseconds: 2345));
    expect(draft.lrc, isNull);
    draft.setTime(1, const Duration(seconds: 1));
    expect(draft.lrc, '[00:00.000]Corrected first\n[00:01.000]New line\n[00:02.345]Second');
    expect(draft.fits(const Duration(seconds: 2)), isFalse);
    draft.setTime(1, const Duration(seconds: 4));
    expect(draft.ordered, isFalse);
    expect(draft.lrc, isNull);
  });

  test('your earlier or later adjustment stays with the lines you don’t retime', () {
    final draft = LyricsDraft(Lyrics(synced: Lyrics.parseLrc('[00:01.000]One\n[00:05.000]Two')), shift: const Duration(seconds: 2));
    expect(draft.timeOf(0), const Duration(seconds: 3));
    expect(draft.unchanged, isTrue);
    // Text alone leaves the times, and so the adjustment, as they are.
    expect(draft.lrc, contains('[00:01.000]'));
    expect(draft.heardLrc, contains('[00:03.000]'));
    expect(draft.lineAt(const Duration(seconds: 4)), 0);
    expect(draft.lineAt(const Duration(seconds: 7)), 1);
    draft.setTime(1, const Duration(seconds: 8));
    expect(draft.timeOf(0), const Duration(seconds: 3));
    expect(draft.lrc, allOf(contains('[00:03.000]One'), contains('[00:08.000]Two')));
  });

  test('an unfinished edit is kept whole, and shifted or out-of-order times show', () {
    final lyrics = Lyrics(synced: Lyrics.parseLrc('[00:01.000]One\n[00:05.000]Two'));
    final draft = LyricsDraft(lyrics)..shiftAll(const Duration(milliseconds: -2000));
    expect([draft.timeOf(0), draft.timeOf(1)], [Duration.zero, const Duration(seconds: 3)]);
    draft.setTime(0, const Duration(seconds: 4));
    expect(draft.outOfOrder(1), isTrue);
    final again = LyricsDraft(lyrics);
    expect(again.restore(draft.encode()), isTrue);
    expect(again.lines, draft.lines);
    expect(again.restore('nonsense'), isFalse);
  });

  test('word file is retained for unchanged lyrics and flagged for a destructive edit', () {
    final lyrics = Lyrics(synced: Lyrics.parseLrc('[00:01.234]Hello again'));
    final draft = LyricsDraft(lyrics, originalWords: wordFile);
    expect(draft.words, wordFile);
    draft.replaceText('Hello there');
    expect(draft.words, isNull);
    expect(draft.losesWords, isTrue);
    draft.replaceText('Hello again');
    expect(draft.words, wordFile);
  });

  test('local overrides beat missing cache, use raw time in editor, and sync instrumental choices', () async {
    final temp = await Directory.systemTemp.createTemp('arion_edit_lyrics');
    addTearDown(() => temp.delete(recursive: true));
    final t = Track(id: 'test:song', title: 'Test song', origin: TrackOrigin.link);
    final service = LyricsService(dir: () async => temp)..offline = true;
    addTearDown(service.dispose);
    expect(await service.get(t), isNull);
    await service.setShift(t, const Duration(milliseconds: 500));
    await service.saveCustom(t, plain: 'Hello again', lrc: '[00:01.234]Hello again', words: wordFile);
    expect(service.cached(t)?.synced?.single.time, const Duration(milliseconds: 1734));
    final edit = await service.forEditing(t);
    expect(edit.lyrics?.synced?.single.time, const Duration(milliseconds: 1234));
    expect(edit.words, wordFile);
    await service.saveCustom(t, plain: 'New text', lrc: '[00:02.345]New text', resetShift: true);
    expect(service.shiftOf(t), Duration.zero);
    expect(service.cached(t)?.synced?.single.time, const Duration(milliseconds: 2345));
    final restored = LyricsService(dir: () async => temp)..offline = true;
    addTearDown(restored.dispose);
    expect((await restored.get(t))?.synced?.single.text, 'New text');
    await service.saveCustom(t, plain: '', instrumental: true);
    expect(service.cached(t)?.instrumental, isTrue);
    final otherDir = await Directory.systemTemp.createTemp('arion_edit_sync');
    addTearDown(() => otherDir.delete(recursive: true));
    final other = LyricsService(dir: () async => otherDir)..offline = true;
    addTearDown(other.dispose);
    await other.takeChoices(await service.backupChoices());
    expect((await other.get(t))?.instrumental, isTrue);
    await service.unchoose(t);
    expect(await service.get(t), isNull);
  });

  test('automatic fetch finishing after a custom save cannot override it', () async {
    final temp = await Directory.systemTemp.createTemp('arion_edit_race');
    addTearDown(() => temp.delete(recursive: true));
    final waiting = Completer<void>(), reply = Completer<http.Response>();
    final t = Track(id: 'test:race', title: 'Test song', artist: 'Test artist',
      duration: const Duration(seconds: 10), origin: TrackOrigin.link);
    final service = LyricsService(dir: () async => temp, client: MockClient((r) {
      if (!waiting.isCompleted) waiting.complete();
      return reply.future;
    }));
    addTearDown(service.dispose);
    final fetching = service.get(t);
    await waiting.future;
    await service.saveCustom(t, plain: 'My lyrics');
    reply.complete(http.Response('{"trackName":"Test song","plainLyrics":"Some other lyrics"}', 200));
    expect((await fetching)?.plain, 'My lyrics');
    expect((await service.get(t))?.plain, 'My lyrics');
  });

  test('proof of work hashes prefix and nonce without a colon', () {
    const prefix = 'test';
    final target = '0${List.filled(63, 'f').join()}';
    final token = solveLyricsChallenge(prefix, target);
    final nonce = token.split(':').last;
    expect(token.startsWith('test:'), isTrue);
    final digest = sha256.convert(utf8.encode('$prefix$nonce')).toString();
    expect(digest.startsWith('0'), isTrue);
  });

  test('publisher checks exact metadata, obtains fresh challenge and sends only reviewed payload', () async {
    final calls = <String>[];
    final publisher = LyricsPublisher(client: MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      expect(request.headers['user-agent'], contains('Arion'));
      switch (request.url.path) {
        case '/api/get':
          expect(request.url.queryParameters['track_name'], 'Test song (live)');
          return http.Response('{"hasWordSync":true}', 200);
        case '/api/request-challenge':
          return http.Response(jsonEncode({'prefix': 'test', 'target': List.filled(64, 'f').join()}), 200);
        case '/api/publish':
          expect(request.headers['x-publish-token'], 'test:0');
          expect(jsonDecode(request.body), {
            'trackName': 'Test song (live)', 'artistName': 'Artist', 'albumName': 'Album',
            'duration': 10.5, 'plainLyrics': 'Original test line', 'syncedLyrics': '[00:01.234]Original test line',
          });
          return http.Response('', 201);
        default: throw StateError('Unexpected URL');
      }
    }));
    const entry = LyricsSubmission(title: 'Test song (live)', artist: 'Artist', album: 'Album',
      duration: Duration(milliseconds: 10500), plain: 'Original test line',
      synced: '[00:01.234]Original test line', instrumental: false);
    expect(await publisher.existing(entry), (exists: true, wordSynced: true));
    await publisher.publish(entry);
    expect(calls, ['GET /api/get', 'POST /api/request-challenge', 'POST /api/publish']);
  });

  test('publication validates timing and never turns empty lyrics into an instrumental by accident', () {
    const bad = LyricsSubmission(title: 'Song', artist: 'Artist', album: 'Album',
      duration: Duration(seconds: 1), plain: 'line', synced: '[00:02.00]line', instrumental: false);
    expect(bad.valid, isFalse);
    const empty = LyricsSubmission(title: 'Song', artist: 'Artist', album: 'Album',
      duration: Duration(seconds: 1), plain: '', synced: null, instrumental: false);
    expect(empty.valid, isFalse);
    const instrumental = LyricsSubmission(title: 'Song', artist: 'Artist', album: 'Album',
      duration: Duration(seconds: 1), plain: '', synced: null, instrumental: true);
    expect(instrumental.valid, isTrue);
    expect(instrumental.body['plainLyrics'], '');
    expect(instrumental.body['syncedLyrics'], '');
  });
}
