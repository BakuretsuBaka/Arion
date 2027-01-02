import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/core/track_query.dart';
import 'package:arion/services/lyrics.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late LyricsService lyrics;
  var asked = 0;

  final song = Track(id: 'youtube:a', title: 'Song', artist: 'Band', album: 'Record', origin: TrackOrigin.youtube);

  setUp(() async {
    asked = 0;
    dir = await Directory.systemTemp.createTemp('lyrics_search');
    lyrics = LyricsService(
      dir: () async => dir,
      client: MockClient((_) async {
        asked++;
        return http.Response('', 404);
      }),
    )..searchLyrics = true;
    FieldQuery.sung = lyrics.sings;
  });

  tearDown(() async {
    FieldQuery.sung = null;
    lyrics.dispose();
    await dir.delete(recursive: true);
  });

  Future<void> saved(Track t, Map<String, Object?> json) async {
    final file = File(p.join(dir.path, 'lyrics', '${sha256.convert(utf8.encode(t.id))}.json'));
    await file.create(recursive: true);
    await file.writeAsString(jsonEncode(json));
  }

  /// [query] once the lyrics it asked about are read.
  Future<bool> finds(String query, [Track? of]) async {
    final t = of ?? song;
    final before = lyrics.searchRevision;
    if (trackMatcher(query)(t)) return true;
    for (var i = 0; i < 200 && lyrics.searchRevision == before; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return trackMatcher(query)(t);
  }

  test('finds words sung in a song, as written, without asking online', () async {
    await saved(song, {'lrc': '[00:01.00] Don’t stop me\n[00:03.00] now, I’m having', 'plain': null});
    expect(await finds('dont stop me now'), isTrue);
    // Still typing.
    expect(await finds('stop me no'), isTrue);
    expect(await finds('having stop'), isFalse);
    expect(await finds('top me now'), isFalse);
    expect(await finds('band'), isTrue);
    expect(await finds('artist:other stop me now'), isFalse);
    expect(asked, 0);
  });

  test('only while the setting and lyrics are on', () async {
    await saved(song, {'plain': 'somewhere over the rainbow'});
    expect(await finds('over the rainbow'), isTrue);
    lyrics.searchLyrics = false;
    expect(trackMatcher('over the rainbow')(song), isFalse);
    lyrics.searchLyrics = true;
    lyrics.enabled = false;
    expect(trackMatcher('over the rainbow')(song), isFalse);
  });

  test('lyrics: searches them with the setting off', () async {
    await saved(song, {'plain': 'somewhere over the rainbow'});
    lyrics.searchLyrics = false;
    expect(await finds('lyrics:"over the rainbow"'), isTrue);
    expect(await finds('lyrics:rainbow artist:band'), isTrue);
    expect(trackMatcher('lyrics:"under the sea"')(song), isFalse);
    expect(trackMatcher('lyrics:rainbow artist:other')(song), isFalse);
    // Still typing the label asks for nothing.
    expect(trackMatcher('lyrics:')(song), isTrue);
    expect(trackMatcher('over the rainbow')(song), isFalse);
    expect(asked, 0);
  });

  test('reads the lyrics beside a file, and chosen ones instead', () async {
    final audio = await File(p.join(dir.path, 'a.mp3')).writeAsBytes([0]);
    await File(p.join(dir.path, 'a.lrc')).writeAsString('[00:01.00] yellow submarine');
    final local = Track(id: 'local:${audio.path}', title: 'A', artist: 'B', album: 'C', path: audio.path, origin: TrackOrigin.local);
    expect(await finds('yellow submarine', local), isTrue);
    await lyrics.takeChoices({local.id: {'lyrics': {'plain': 'purple rain'}}});
    expect(await finds('purple rain', local), isTrue);
    expect(trackMatcher('yellow submarine')(local), isFalse);
  });
}
