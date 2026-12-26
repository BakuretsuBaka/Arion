import 'dart:async';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/direct_download.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/game_radio.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:arion/sources/zophar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Never finds the song's address, so that a transfer stays under way.
class _Silent extends StreamResolver {
  _Silent() : super(MusifySource(), YtDlp(), KhinsiderSource());
  @override
  Future<ResolvedStream> resolve(Track t, {String? excludeFormat}) => Completer<ResolvedStream>().future;
}

void main() {
  test('a transfer stops at its size limit, told or not told the size', () async {
    final dir = await Directory.systemTemp.createTemp('arion-limit');
    addTearDown(() => dir.delete(recursive: true));
    for (final length in [100, null]) {
      final client = MockClient.streaming((request, body) async =>
          http.StreamedResponse(Stream.value(List.filled(100, 1)), 200, contentLength: length));
      await expectLater(
        downloadDirect(ResolvedStream('https://example.invalid/a.mp3'), dir, 'mp3', RequestCancellation(), (_) {}, client: client, maxBytes: 50),
        throwsA(isA<DownloadTooLargeException>()),
      );
    }
    final client = MockClient.streaming((request, body) async => http.StreamedResponse(Stream.value(List.filled(100, 1)), 200));
    final file = await downloadDirect(ResolvedStream('https://example.invalid/a.mp3'), dir, 'mp3', RequestCancellation(), (_) {}, client: client, maxBytes: 100);
    expect(file.lengthSync(), 100);
  });

  test('switching to Offline mode stops the song being fetched ahead', () async {
    final dir = await Directory.systemTemp.createTemp('arion-ahead');
    addTearDown(() => dir.delete(recursive: true));
    final downloads = DownloadService(_Silent());
    addTearDown(downloads.dispose);
    final cancellation = RequestCancellation();
    final song = Track(id: 'saavn:a', title: 'A', duration: const Duration(seconds: 100), origin: TrackOrigin.saavn, uri: 'https://example.invalid/a.mp3');
    unawaited(downloads.fetchAhead(song, dir, cancellation).then<void>((_) {}, onError: (Object _) {}));
    await pumpEventQueue();
    expect(cancellation.isCancelled, isFalse);
    downloads.offline = true;
    expect(cancellation.isCancelled, isTrue);
    await expectLater(downloads.fetchAhead(song, dir, RequestCancellation()), throwsA(isA<SocketException>()));
  });

  test('a game radio doesn’t wait long for the series once it has the game', () async {
    final zophar = ZopharSource(fetch: (url) => url.path == '/music/search'
        ? Completer<String>().future
        : Future.value('<div id="music_info"><h2>Lantern Quest</h2></div><table id="tracklist"><tr class="trackrow"><td class="name">LQ01</td><td class="length">2:00</td><td class="download"><a href="https://fi.zophar.net/soundfiles/snes/one/1.mp3">mp3</a></td></tr></table>'));
    final seed = Track(id: 'zophar:x', title: 'Theme', artist: 'Studio', album: 'Lantern Quest', origin: TrackOrigin.zophar, pageUrl: 'https://www.zophar.net/music/snes/one');
    final clock = Stopwatch()..start();
    final radio = await gameRadio(seed, [zophar], headStart: const Duration(milliseconds: 100), seriesWait: const Duration(seconds: 8));
    expect(radio!.map((t) => t.title), ['Theme', 'LQ01']);
    expect(clock.elapsed, lessThan(const Duration(seconds: 4)));
  });

  test('two askers of moods and genres share one request, and a failure is asked again', () async {
    var asked = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      asked++;
      request.response.statusCode = asked == 1 ? 404 : 200;
      request.response.write('{}');
      await request.response.close();
    });
    final source = YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}');
    final first = [source.categories(), source.categories()];
    for (final one in first) {
      await expectLater(one, throwsA(anything));
    }
    expect(asked, 1);
    await Future.wait([source.categories(), source.categories()]);
    await source.categories();
    expect(asked, 2);
  });
}
