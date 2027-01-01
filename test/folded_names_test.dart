import 'dart:convert';
import 'dart:io';

import 'package:arion/core/fold.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/services/search_ranking.dart';
import 'package:arion/services/song_match.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Track _song(String title, String artist, {int? seconds}) => Track(
      id: '$title$artist',
      title: title,
      artist: artist,
      origin: TrackOrigin.saavn,
      uri: 'https://example.invalid/a.mp3',
      duration: seconds == null ? null : Duration(seconds: seconds),
    );

void main() {
  test('letters as they are typed', () {
    expect(foldText('Beyoncé'), 'beyonce');
    expect(foldText('Beyonce\u0301'), 'beyonce');
    expect(foldText('Don’t Łódź Straße'), 'dont lodz strasse');
    expect(foldText('Кино 夜に'), 'кино 夜に');
  });

  test('a song is found without typing its accents and apostrophes', () {
    expect(relevance('beyonce halo', 'Halo', 'Beyoncé'), 105);
    expect(relevance('dont stop me now', 'Don’t Stop Me Now', 'Queen'), 100);
    expect(relevance('beyonce halo', 'Halo', 'Beyoncé'), greaterThan(relevance('beyonce halo', 'Halo (Beyonce cover)', 'someone')));
    expect(catalogSources, containsAll(['hifi', 'netease']));
  });

  test('matching takes them as the same, and other versions still as others', () {
    expect(matchScore('Beyoncé - Halo', _song('Halo', 'Beyonce')), greaterThanOrEqualTo(0.9));
    expect(sameNames(_song('Don’t Stop', 'Queen'), _song('Dont Stop', 'Queen')), isTrue);
    expect(sameNames(_song('Song - Remastered 2011', 'Queen'), _song('Song', 'Queen')), isTrue);
    expect(sameNames(_song('Song', 'Queen'), _song('Song - 2011 Remaster', 'Queen')), isTrue);
    expect(sameNames(_song('Song - Live', 'Queen'), _song('Song', 'Queen')), isFalse);
  });

  group('lyrics', () {
    Map<String, Object?> entry(String title, {String lrc = '[00:10.00]a', double length = 200}) =>
        {'trackName': title, 'artistName': 'Ann', 'duration': length, 'syncedLyrics': lrc};

    test('another song of the same length is not this one', () {
      expect(LyricsService.pickBest([entry('Blue')], title: 'Green', seconds: 200), isNull);
      // Written in another script it may be.
      expect(LyricsService.pickBest([entry('夜に駆ける')], title: 'Yoru ni Kakeru', seconds: 200), isNotNull);
      expect(LyricsService.pickBest([entry('Green Light (Ann song)')], title: 'Green Light', seconds: 200), isNotNull);
    });

    test('chosen lyrics and their timing stay, also when the cache is cleared', () async {
      final dir = Directory.systemTemp.createTempSync('arion_lyrics');
      addTearDown(() => dir.deleteSync(recursive: true));
      LyricsService open() {
        final service = LyricsService(
          dir: () async => dir,
          client: MockClient((r) async => http.Response(jsonEncode(r.url.path.endsWith('/get') ? entry('Green') : [entry('Green'), entry('Green', lrc: '[00:20.00]b')]), 200)),
        );
        addTearDown(service.dispose);
        return service;
      }

      final song = _song('Green', 'Ann', seconds: 200);
      final first = open();
      await first.get(song);
      expect(first.cached(song)!.synced!.single.text, 'a');
      final found = await first.search('Green', 'Ann');
      await first.choose(song, found.last);
      await first.setShift(song, const Duration(milliseconds: 500));
      expect(first.cached(song), same(first.cached(song)));
      await first.clearCache();

      final later = open();
      // What is written into files keeps the lyrics' own times.
      expect((await later.get(song))!.synced!.single.time, const Duration(seconds: 20));
      expect(later.cached(song)!.synced!.single.time, const Duration(seconds: 20, milliseconds: 500));
      expect(later.isChosen(song), isTrue);
      await later.unchoose(song);
      await later.setShift(song, Duration.zero);
      expect((await later.get(song))!.synced!.single.text, 'a');
    });
  });
}
