import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/zophar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const page = 'https://www.zophar.net/music/nintendo-64-usf/some-game';
const files = 'https://fi.zophar.net/soundfiles/nintendo-64-usf/some-game';

ZopharSource zophar({required bool flac}) => ZopharSource(
  preferFlac: () => flac,
  fetch: (_) async => '''
    <div id="music_info"><h2>Some Game</h2></div>
    <table id="tracklist">
      <tr class="trackrow"><td class="name">Title Theme</td><td class="length">3:46</td>
        <td class="download"><a href="$files/02%20Title%20Theme.mp3">Download MP3</a></td>
        <td class="download"><a href="$files/02%20Title%20Theme.flac">Download FLAC</a></td></tr>
      <tr class="trackrow"><td class="name">Only Mp3</td><td class="length">1:00</td>
        <td class="download"><a href="$files/03%20Only%20Mp3.mp3">Download MP3</a></td></tr>
      <tr class="trackrow"><td class="name">Other Flac</td><td class="length">1:00</td>
        <td class="download"><a href="$files/04%20Other%20Flac.mp3">Download MP3</a></td>
        <td class="download"><a href="$files/99%20Different.flac">Download FLAC</a></td></tr>
    </table>
  ''',
);

void main() {
  test('Zophar gives MP3 unless you prefer FLAC, and FLAC only where the game has it', () async {
    final mp3 = await zophar(flac: false).album(page);
    expect([for (final t in mp3) t.uri!.split('/').last], ['02%20Title%20Theme.mp3', '03%20Only%20Mp3.mp3', '04%20Other%20Flac.mp3']);
    expect({for (final t in mp3) t.downloadExtension}, {'mp3'});

    final flac = await zophar(flac: true).album(page);
    expect([for (final t in flac) t.uri!.split('/').last], ['02%20Title%20Theme.flac', '03%20Only%20Mp3.mp3', '04%20Other%20Flac.mp3']);
    expect([for (final t in flac) t.downloadExtension], ['flac', 'mp3', 'mp3']);
    // The same song either way.
    expect([for (final t in flac) t.id], [for (final t in mp3) t.id]);
  });

  KhinsiderSource khinsider({required bool flac, bool has = true}) => KhinsiderSource(
    preferFlac: () => flac,
    fetch: (uri) async => jsonEncode({
      'mp3': 'https://files.invalid/a.mp3',
      if (has) 'flac': 'https://files.invalid/a.flac',
      'directUrl': has ? 'https://files.invalid/a.flac' : 'https://files.invalid/a.mp3',
    }),
  );
  final song = Track(id: 'khinsider:x', title: 'A', origin: TrackOrigin.khinsider, uri: 'khinsider:https://downloads.khinsider.com/x.mp3');

  test('KHInsider plays the MP3 unless you prefer FLAC and the album has one', () async {
    expect((await khinsider(flac: false).stream(song)).url, 'https://files.invalid/a.mp3');
    expect((await khinsider(flac: true).stream(song)).url, 'https://files.invalid/a.flac');
    expect((await khinsider(flac: true, has: false).stream(song)).url, 'https://files.invalid/a.mp3');
  });

  test('prefering FLAC is off until you turn it on', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect(settings.preferFlac, isFalse);
    settings.preferFlac = true;
    expect(settings.preferFlac, isTrue);
  });
}
