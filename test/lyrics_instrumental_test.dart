import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final song = Track(id: 'a', title: 'A Song', artist: 'Someone', duration: Duration(seconds: 100), origin: TrackOrigin.link);
  Map<String, Object?> entry(String? lrc) => {'trackName': 'A Song', 'duration': 100, 'instrumental': lrc == null, 'syncedLyrics': lrc};

  Future<Lyrics?> ask(int withWords, {String? saved}) async {
    final dir = await Directory.systemTemp.createTemp('lyrics_test');
    addTearDown(() => dir.delete(recursive: true));
    LyricsService service() => LyricsService(
      dir: () async => dir,
      client: MockClient((r) async => http.Response(
        jsonEncode(r.url.path.endsWith('/get') ? entry(null) : [entry(null), for (var i = 0; i < withWords; i++) entry('[00:01.00]made up')]),
        200,
      )),
    );
    final first = await service().get(song);
    if (saved != null) {
      // As an earlier version saved it.
      final file = Directory('${dir.path}/lyrics').listSync().single as File;
      await file.writeAsString(saved);
      return service().get(song);
    }
    return first;
  }

  test('an "instrumental" entry gives way to two entries with words', () async {
    expect((await ask(2))!.synced, isNotEmpty);
  });

  test('one entry alone does not outweigh "instrumental"', () async {
    expect((await ask(1))!.instrumental, isTrue);
  });

  test('a saved "instrumental" is asked about once more', () async {
    expect((await ask(2, saved: '{"lrc":null,"plain":null,"instrumental":true}'))!.synced, isNotEmpty);
  });
}
