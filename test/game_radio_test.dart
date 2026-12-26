import 'dart:async';
import 'dart:math';

import 'package:arion/core/track.dart';
import 'package:arion/services/game_radio.dart';
import 'package:arion/services/song_radio.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/zophar.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('games of one series share its name', () {
    for (final title in ['Legend of Zelda, The - Ocarina of Time', 'Legend of Zelda 2, The - The Adventure of Link', 'The Legend of Zelda: Majora’s Mask']) {
      expect(gameSeries(title), 'legend of zelda', reason: title);
    }
    expect(gameSeries('Final Fantasy VII'), 'final fantasy');
  });

  test('Zophar stands in when the KHInsider mirror doesn’t answer', () async {
    final khinsider = KhinsiderSource(fetch: (_) async => throw Exception('down'));
    final zophar = ZopharSource(fetch: (url) async => url.path == '/music/search'
        ? '<div id="gamelistpage"><table id="gamelist"><tr><td class="name"><a href="/music/snes/one">Lantern Quest</a></td></tr></table></div>'
        : '<div id="music_info"><h2>Lantern Quest</h2></div><table id="tracklist"><tr class="trackrow"><td class="name">LQ01</td><td class="length">2:00</td><td class="download"><a href="https://fi.zophar.net/soundfiles/snes/one/1.mp3">mp3</a></td></tr></table>');
    final seed = Track(id: 'khinsider:x', title: 'Theme', artist: 'Studio', album: 'Lantern Quest', origin: TrackOrigin.khinsider, pageUrl: 'https://downloads.khinsider.com/game-soundtracks/album/lantern-quest/theme.mp3');
    final radio = await gameRadio(seed, [khinsider, zophar]);
    expect(radio!.map((t) => t.title), ['Theme', 'LQ01']);
    expect(await gameRadio(seed, [khinsider]), isNull);
  });

  test('a silent mirror isn’t waited out before Zophar is asked', () async {
    final khinsider = KhinsiderSource(fetch: (_) => Completer<String>().future);
    final zophar = ZopharSource(fetch: (url) async => url.path == '/music/search'
        ? '<div id="gamelistpage"><table id="gamelist"><tr><td class="name"><a href="/music/snes/one">Lantern Quest</a></td></tr></table></div>'
        : '<div id="music_info"><h2>Lantern Quest</h2></div><table id="tracklist"><tr class="trackrow"><td class="name">LQ01</td><td class="length">2:00</td><td class="download"><a href="https://fi.zophar.net/soundfiles/snes/one/1.mp3">mp3</a></td></tr></table>');
    final seed = Track(id: 'khinsider:x', title: 'Theme', artist: 'Studio', album: 'Lantern Quest', origin: TrackOrigin.khinsider, pageUrl: 'https://downloads.khinsider.com/game-soundtracks/album/lantern-quest/theme.mp3');
    final clock = Stopwatch()..start();
    final radio = await gameRadio(seed, [khinsider, zophar], headStart: const Duration(milliseconds: 100), seriesWait: const Duration(seconds: 1));
    expect(radio!.map((t) => t.title), ['Theme', 'LQ01']);
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a game song’s radio is its soundtrack and its series', () async {
    String game(String title, String slug, List<(String, String)> songs) =>
        '<div id="music_info"><h2>$title</h2></div><table id="tracklist">${[
          for (final (i, (name, length)) in songs.indexed)
            '<tr class="trackrow"><td class="name">$name</td><td class="length">$length</td><td class="download"><a href="https://fi.zophar.net/soundfiles/snes/$slug/$i.mp3">mp3</a></td></tr>',
        ].join()}</table>';
    String row(String title, String slug) => '<tr><td class="name"><a href="/music/snes/$slug">$title</a></td></tr>';
    final zophar = ZopharSource(fetch: (url) async {
      if (url.path == '/music/search') {
        return '<div id="gamelistpage"><table id="gamelist">${row('Lantern Quest', 'one')}${row('Lantern Quest 2', 'two')}${row('Lantern Quest - Tides', 'tides')}${row('Harbour Racer', 'race')}</table></div>';
      }
      return switch (url.pathSegments.last) {
        'one' => game('Lantern Quest', 'one', [('LQ01', '2:00'), ('LQ02', '1:30'), ('Jingle', '0:04'), ('LQ03', '3:00')]),
        'two' => game('Lantern Quest 2', 'two', [('Second', '2:00')]),
        'tides' => game('Lantern Quest - Tides', 'tides', [('Third', '2:00')]),
        _ => throw StateError('not of the series'),
      };
    });
    final seed = (await zophar.album('https://www.zophar.net/music/snes/one')).first;
    final radio = await buildSongRadio(seed, [zophar]);
    expect(radio.first.id, seed.id);
    expect(radio.skip(1).map((t) => t.title).toSet(), {'LQ02', 'LQ03', 'Second', 'Third'});
    expect(await gameRadio(seed.copyWith(origin: TrackOrigin.saavn), [zophar], random: Random(1)), isNull);
  });
}
