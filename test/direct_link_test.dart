import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:arion/sources/direct_link.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

http.Client _serving(Uint8List body, {int status = 200, String type = 'audio/mpeg', Map<String, String> headers = const {}}) =>
    MockClient.streaming((request, _) async => http.StreamedResponse(Stream.value(body), status, headers: {'content-type': type, ...headers}));

/// A tiny mp3 saying what is given about itself.
Future<Uint8List> _mp3({String? title}) async {
  final dir = await Directory.systemTemp.createTemp('arion_link_test');
  addTearDown(() => dir.delete(recursive: true));
  final frame = [0xff, 0xfb, 0x90, 0x00, ...List.filled(413, 0)];
  final file = File(p.join(dir.path, 'a.mp3'))..writeAsBytesSync([for (var i = 0; i < 20; i++) ...frame]);
  if (title != null) {
    await TrackMetadata.tag(
      file.path,
      Track(id: 'x', title: title, artist: 'Tagged Artist', album: 'Tagged Album', origin: TrackOrigin.local),
    );
  }
  return file.readAsBytesSync();
}

void main() {
  test('which links are audio files', () {
    expect(DirectLink.isAudio('https://example.com/music/song.mp3'), isTrue);
    expect(DirectLink.isAudio('  http://example.com/a/b.M4A?token=1#t  '), isTrue);
    expect(DirectLink.isAudio('https://example.com/song.flac'), isTrue);
    expect(DirectLink.isAudio('https://example.com/page.html'), isFalse);
    expect(DirectLink.isAudio('https://example.com/song'), isFalse);
    expect(DirectLink.isAudio('https://example.com'), isFalse);
    expect(DirectLink.isAudio('ftp://example.com/song.mp3'), isFalse);
    expect(DirectLink.isAudio('https://user:pw@example.com/song.mp3'), isFalse);
    expect(DirectLink.isAudio('my song.mp3'), isFalse);
    expect(DirectLink.isAudio('https://example.com/a song.mp3'), isFalse);
  });

  test('an http link is taken over https when that serves the file', () async {
    final body = await _mp3();
    final asked = <String>[];
    http.Client server({required String secureType, int secureStatus = 206}) => MockClient.streaming((request, _) async {
          asked.add(request.url.scheme);
          final secure = request.url.scheme == 'https';
          return http.StreamedResponse(Stream.value(body), secure ? secureStatus : 206, headers: {'content-type': secure ? secureType : 'audio/mpeg'});
        });
    Future<String> loaded(String url, http.Client client, {bool Function(String)? known}) async {
      asked.clear();
      return (await DirectLink.load(url, client: client, known: known)).track.uri!;
    }

    const link = 'http://files.example.com/a.mp3';
    expect(await loaded(link, server(secureType: 'audio/mpeg')), 'https://files.example.com/a.mp3');
    expect(asked, ['https']);
    for (final broken in [server(secureType: 'text/html'), server(secureType: 'image/png'), server(secureType: 'audio/mpeg', secureStatus: 404)]) {
      expect(await loaded(link, broken), link);
      expect(asked, ['https', 'http']);
    }
    // Saved before as it was: kept, so it isn't added a second time.
    expect(await loaded(link, server(secureType: 'audio/mpeg'), known: (id) => id == 'link:$link'), link);
    expect(asked, ['http']);
    for (final own in ['http://192.168.1.5/a.mp3', 'http://files.example.com:8080/a.mp3']) {
      expect(await loaded(own, server(secureType: 'audio/mpeg')), own);
    }
  });

  test('a tagged file brings its own title, artist and album', () async {
    final song = await DirectLink.load('https://example.com/dl/0042.mp3', client: _serving(await _mp3(title: 'Real Title')));
    expect(song.track.title, 'Real Title');
    expect(song.track.artist, 'Tagged Artist');
    expect(song.track.album, 'Tagged Album');
    expect(song.track.origin, TrackOrigin.link);
    expect(song.track.id, 'link:https://example.com/dl/0042.mp3');
    expect(song.track.uri, 'https://example.com/dl/0042.mp3');
    expect(song.track.downloadExtension, 'mp3');
  });

  test('the length comes from the size of the whole file, of which only the start is read', () async {
    final head = await _mp3();
    // 128 kbit/s: 16000 bytes a second, so 3.2 MB is 200 seconds.
    final song = await DirectLink.load(
      'https://example.com/long.mp3',
      client: _serving(head, status: 206, headers: {'content-range': 'bytes 0-${head.length - 1}/3200000'}),
    );
    expect(song.track.title, 'long');
    expect(song.track.duration!.inSeconds, inInclusiveRange(195, 205));
    // Without a size there is no length (the player finds it when it plays).
    final unknown = await DirectLink.load('https://example.com/long.mp3', client: _serving(head));
    expect(unknown.track.duration == null || unknown.track.duration!.inSeconds < 5, isTrue);
  });

  test('without tags the file name is used', () async {
    final song = await DirectLink.load('https://example.com/Some%20Band_Name%20-%20Fine_Song.mp3', client: _serving(await _mp3()));
    expect(song.track.title, 'Fine Song');
    expect(song.track.artist, 'Some Band Name');
    final plain = await DirectLink.load('https://example.com/just_a_name.mp3', client: _serving(Uint8List.fromList([1, 2, 3])));
    expect(plain.track.title, 'just a name');
    expect(plain.track.artist, 'Unknown artist');
  });

  test('a page, an error or nothing is refused', () async {
    await expectLater(DirectLink.load('https://example.com/a.mp3', client: _serving(Uint8List(5), type: 'text/html; charset=utf-8')), throwsException);
    await expectLater(DirectLink.load('https://example.com/a.mp3', client: _serving(Uint8List(5), status: 404)), throwsException);
    await expectLater(DirectLink.load('https://example.com/a.html'), throwsException);
  });

  test('a shared web-link song is accepted from another device', () {
    final t = trackFromExternalJson({
      'id': 'link:https://example.com/a.mp3',
      'origin': 'link',
      'title': 'A',
      'uri': 'https://example.com/a.mp3',
    });
    expect(t?.origin, TrackOrigin.link);
    expect(trackFromExternalJson({'id': 'link:x', 'origin': 'link', 'uri': 'file:///etc/passwd'}), isNull);
  });
}
