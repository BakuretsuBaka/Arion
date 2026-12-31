import 'dart:io';

import 'package:arion/services/arion_server.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/sources/source.dart' show httpClient;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(() {
    ArionServer.useFelikode = false;
    httpClient.offline = false;
  });

  const song = SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries');

  test('the setting chooses where new links lead, and both addresses open', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect(settings.arionServer, 'github');
    final github = song.encode();
    expect(github, startsWith('https://bakuretsubaka.github.io/Arion/s/#'));

    settings.arionServer = 'felikode';
    final own = song.encode();
    expect(own, startsWith('https://arion.feliko.de/s/#'));
    expect(PlaylistCode.encode('Mix', const []), startsWith('https://arion.feliko.de/p/#'));
    for (final link in [github, own]) {
      expect(SongCode.decode('listen: $link')!.title, song.title, reason: link);
    }
    expect(PlaylistCode.decode(PlaylistCode.encode('Mix', const []))!.name, 'Mix');
    // Remembered for the next start.
    ArionServer.useFelikode = false;
    SettingsService(await SharedPreferences.getInstance());
    expect(ArionServer.useFelikode, isTrue);
  });

  test('only arion.feliko.de links are shortened, and the long one stays when that fails', () async {
    var asked = 0;
    final client = MockClient((request) async {
      asked++;
      expect(request.url.toString(), 'https://arion.feliko.de/shorten');
      expect(request.headers['x-arion'], '1');
      return http.Response('https://arion.feliko.de/track/abc123', 200);
    });
    final github = song.encode();
    ArionServer.useFelikode = true;
    final own = song.encode();
    expect(await ArionServer.shorten(github, client: client), github);
    expect(await ArionServer.shorten('https://example.com/song', client: client), 'https://example.com/song');
    expect(asked, 0);
    expect(await ArionServer.shorten(own, client: client), 'https://arion.feliko.de/track/abc123');
    for (final bad in [http.Response('nope', 500), http.Response('<html>', 200), http.Response('https://evil.example/track/abc123', 200)]) {
      expect(await ArionServer.shorten(own, client: MockClient((_) async => bad)), own);
    }
    expect(await ArionServer.shorten(own, client: MockClient((_) => throw http.ClientException('offline'))), own);
    ArionServer.useFelikode = false;
    expect(await ArionServer.shorten(own, client: client), own);
  });

  test('Offline mode keeps the long link and asks no server', () async {
    ArionServer.useFelikode = true;
    httpClient.offline = true;
    // As the app calls it, with no client of its own.
    expect(ArionServer.client, same(httpClient));
    expect(await ArionServer.shorten(song.encode()), song.encode());
    await expectLater(ArionServer.expand('https://arion.feliko.de/track/abc123'), throwsA(isA<SocketException>()));
  });

  test('a short link is found in a message and leads only to Arion’s own pages', () async {
    const short = 'https://arion.feliko.de/playlist/joxrjo';
    expect(ArionServer.shortLink('here: $short.'), short);
    for (final other in ['https://arion.feliko.de/playlist/joxrjo7', 'https://arion.feliko.de/p/#abc', 'https://arion.feliko.de/']) {
      expect(ArionServer.shortLink(other), isNull, reason: other);
    }
    Future<String?> expand(http.Response answer) => ArionServer.expand(short, client: MockClient((request) async {
          expect(request.url.toString(), '$short?raw');
          return answer;
        }));
    expect(await expand(http.Response('https://arion.feliko.de/p/#abc', 200)), 'https://arion.feliko.de/p/#abc');
    expect(await expand(http.Response('https://evil.example/', 200)), isNull);
    expect(await expand(http.Response('No such link', 404)), isNull);
    expect(expand(http.Response('', 500)), throwsA(isA<http.ClientException>()));
  });
}
