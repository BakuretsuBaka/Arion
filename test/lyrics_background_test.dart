import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  test('downloaded songs get lyrics after others were looked up online', () async {
    // A real connection: it can't be handed to the isolate that reads the file.
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) => request.response
      ..write('{"trackName":"Song","syncedLyrics":"[00:01.00]words"}')
      ..close());
    final dir = Directory.systemTemp.createTempSync('arion_lyrics_background');
    final file = File('${dir.path}/song.mp3')..writeAsBytesSync([0]);
    final client = _Local(server.port);
    final lyrics = LyricsService(client: client, dir: () async => dir, fileFor: (_) => file.path);
    addTearDown(() async {
      lyrics.dispose();
      client.close();
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });
    for (final id in ['a', 'b', 'c']) {
      final song = Track(id: id, title: 'Song', artist: 'Ann', origin: TrackOrigin.saavn, duration: const Duration(seconds: 100));
      expect((await lyrics.get(song))?.synced?.single.text, 'words', reason: id);
    }
  });
}

/// Sends everything to the test's own server.
class _Local extends http.BaseClient {
  _Local(this.port);
  final int port;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      HttpOverrides.runWithHttpOverrides(() => _inner.send(http.Request(request.method, Uri.parse('http://127.0.0.1:$port/'))), _Real());

  @override
  void close() => _inner.close();
}

class _Real extends HttpOverrides {}
