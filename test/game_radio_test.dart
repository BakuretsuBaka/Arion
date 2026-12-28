import 'dart:convert';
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

  test('names of consoles, editions and albums don’t hide a series', () {
    for (final title in ['Mario Kart DS', 'Mario Kart 8 Deluxe', 'Mario Kart Wii', 'Mario Kart 64 Original Soundtrack (1997)', 'Mario Kart - Super Circuit']) {
      expect(gameSeries(title), 'mario kart', reason: title);
    }
    expect(gameSeries('Chrono Trigger Original Soundtrack'), 'chrono trigger');
    expect(gameSeries('Final Fantasy X-2'), 'final fantasy');
    expect(gameName('Legend of Zelda, The - Ocarina of Time'), gameName('The Legend of Zelda: Ocarina of Time (N64) [gamerip]'));
    // Nothing would be left of these.
    expect(gameSeries('1942'), '1942');
    expect(gameSeries('Wii Sports'), 'wii sports');
  });

  // Every game has forty songs, named after it.
  ZopharSource catalog(Map<String, List<String>> games) {
    String slug(String title) => title.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');
    return ZopharSource(fetch: (url) async {
      if (url.path == '/music/search') {
        final asked = url.queryParameters['search']!;
        return '<div id="gamelistpage"><table id="gamelist">${[
          for (final title in games.keys)
            if (title.toLowerCase().contains(asked)) '<tr><td class="name"><a href="/music/snes/${slug(title)}">$title</a></td></tr>',
        ].join()}</table></div>';
      }
      final title = games.keys.firstWhere((t) => slug(t) == url.pathSegments.last);
      return '<div id="music_info"><h2>$title</h2></div><table id="tracklist">${[
        for (var i = 0; i < 40; i++)
          '<tr class="trackrow"><td class="name">$title $i</td><td class="length">2:00</td><td class="download"><a href="https://fi.zophar.net/soundfiles/snes/${slug(title)}/$i.mp3">mp3</a></td></tr>',
      ].join()}</table><div id="game_related">${[
        for (final other in games[title]!) '<div class="gameIcon"><a href="/music/snes/${slug(other)}"><img src="x"></a><p><a href="/music/snes/${slug(other)}">$other</a></p></div>',
      ].join()}</div>';
    });
  }

  Map<String, int> count(List<Track> radio) {
    final out = <String, int>{};
    for (final t in radio.skip(1)) {
      out.update(t.album, (n) => n + 1, ifAbsent: () => 1);
    }
    return out;
  }

  test('a radio is shared between the game, its series and games liked with it', () async {
    final zophar = catalog({
      'Lantern Quest': ['Harbour Racer', 'Moon Diner', 'Passing Fad'],
      'Lantern Quest 2': [],
      'Lantern Quest Tides': [],
      'Harbour Racer': ['Lantern Quest'],
      'Moon Diner': ['Lantern Quest'],
      'Passing Fad': [],
    });
    final seed = (await zophar.album('https://www.zophar.net/music/snes/lantern-quest')).first;
    for (var i = 0; i < 20; i++) {
      final radio = (await gameRadio(seed, [zophar], random: Random(i)))!;
      expect(radio, hasLength(37));
      expect(radio.map((t) => t.id).toSet(), hasLength(37));
      final n = count(radio);
      expect(n['Lantern Quest'], 12);
      expect(n['Lantern Quest 2']! + n['Lantern Quest Tides']!, 12);
      // Two of three name it in return, so the third is believed too.
      expect(n['Harbour Racer']! + n['Moon Diner']! + n['Passing Fad']!, 12);
      for (var s = 1; s < radio.length; s++) {
        expect(radio[s].album, isNot(radio[s - 1].album));
      }
    }
  });

  test('a list of games that don’t name this one in return is left out', () async {
    final zophar = catalog({
      'Lantern Quest': ['Aardvark Golf', 'Moon Diner', 'Bingo'],
      'Aardvark Golf': [],
      'Bingo': [],
      'Moon Diner': ['Lantern Quest'],
    });
    final seed = (await zophar.album('https://www.zophar.net/music/snes/lantern-quest')).first;
    final n = count((await gameRadio(seed, [zophar]))!);
    // One other game doesn't take half of it.
    expect(n, {'Lantern Quest': 30, 'Moon Diner': 6});
  });

  test('a KHInsider radio has no fan albums, unless it starts from one', () async {
    const base = 'https://downloads.khinsider.com/game-soundtracks/album';
    final khinsider = KhinsiderSource(fetch: (url) async {
      if (url.path == '/api/search') {
        return jsonEncode({
          'items': [
            // More of them than a search shows.
            for (var i = 0; i < 40; i++) {'title': 'Lantern Quest Piano $i', 'url': '$base/piano-$i', 'albumType': 'Arrangement'},
            {'title': 'Lantern Quest', 'url': '$base/one', 'albumType': 'Gamerip'},
            {'title': 'Lantern Quest 2 Original Soundtrack', 'url': '$base/two', 'albumType': 'Soundtrack'},
          ],
        });
      }
      final page = url.queryParameters['url']!;
      return jsonEncode({
        'name': page.split('/').last,
        'tracks': [for (var i = 0; i < 9; i++) {'title': '$i', 'url': '$page/$i.mp3', 'duration': '2:00'}],
      });
    });
    Track seed(String slug, String album) => Track(id: 'khinsider:$base/$slug/x.mp3', title: 'x', album: album, albumId: '$base/$slug', origin: TrackOrigin.khinsider);
    expect(count((await gameRadio(seed('one', 'Lantern Quest'), [khinsider]))!).keys.toSet(), {'one', 'two'});
    final fan = count((await gameRadio(seed('piano-3', 'Lantern Quest Piano 3'), [khinsider], random: Random(1)))!);
    expect(fan.keys, contains('piano-3'));
  });

  test('a game that never comes isn’t waited out when others have songs', () async {
    final zophar = catalog({'Lantern Quest 2': [], 'Lantern Quest 3': []});
    final khinsider = KhinsiderSource(fetch: (_) => Completer<String>().future);
    final seed = Track(id: 'khinsider:x', title: 'x', album: 'Lantern Quest', origin: TrackOrigin.khinsider, albumId: 'https://downloads.khinsider.com/game-soundtracks/album/lantern-quest');
    final clock = Stopwatch()..start();
    final radio = await gameRadio(seed, [khinsider, zophar], headStart: const Duration(milliseconds: 100));
    expect(count(radio!), {'Lantern Quest 2': 18, 'Lantern Quest 3': 18});
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
