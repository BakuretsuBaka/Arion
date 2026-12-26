import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/services/artist_images.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

class _Artists extends OnlineSource {
  _Artists(this.id, this.answer);
  @override
  final String id;
  final Future<List<OnlineResult>> Function() answer;
  @override
  String get name => id;
  @override
  Future<List<OnlineResult>> searchArtists(String query) => answer();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

OnlineResult _artist(String title, String? art) => OnlineResult(title: title, subtitle: '', kind: ResultKind.artist, artUrl: art);

void main() {
  test('Deezer’s grey stand-in is no photo, saved or fresh', () async {
    final stand = File('test/fixtures/deezer_no_photo_250.jpg').readAsBytesSync();
    expect(ArtistImageService.isStockAvatar(stand), isTrue);
    expect(ArtistImageService.isStockAvatar([1, 2, 3, 4]), isFalse);
    final dir = Directory.systemTemp.createTempSync('arion_artist_photos');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/deezer.jpg').writeAsBytesSync(stand);
    File('${dir.path}/index.json').writeAsStringSync(jsonEncode({
      'files': {'alluer': 'deezer.jpg'},
      'checked': {'alluer': 1},
    }));
    final s = ArtistImageService(YouTubeMusicSource(), lookups: [(_) async => null])..offline = true;
    await s.load(directory: dir);
    expect(s.cachedPathFor('Alluer'), isNull);
    expect(File('${dir.path}/deezer.jpg').existsSync(), isFalse);
  });

  test('an address that leads to a stand-in leaves the next lookup to answer', () async {
    final stand = File('test/fixtures/deezer_no_photo_250.jpg').readAsBytesSync();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response
        ..add(request.uri.path == '/stand' ? stand : [9, 8, 7, 6, 5])
        ..close();
    });
    final dir = Directory.systemTemp.createTempSync('arion_artist_photos');
    addTearDown(() => dir.deleteSync(recursive: true));
    final base = 'http://127.0.0.1:${server.port}';
    final s = ArtistImageService(YouTubeMusicSource(), lookups: [(_) async => '$base/stand', (_) async => '$base/real'])
      ..lookupsEnabled = true;
    await s.load(directory: dir);
    final arrived = Completer<void>();
    s.addListener(() {
      if (!arrived.isCompleted) arrived.complete();
    });
    s.pathFor('Alluer');
    await arrived.future.timeout(const Duration(seconds: 10));
    expect(File(s.cachedPathFor('Alluer')!).readAsBytesSync(), [9, 8, 7, 6, 5]);
    // Only the stand-in anywhere: no photo, so the artist's cover shows.
    final alone = ArtistImageService(YouTubeMusicSource(), lookups: [(_) async => '$base/stand']);
    await alone.load(directory: Directory.systemTemp.createTempSync('arion_artist_photos2')..createSync());
    alone.pathFor('Alluer');
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(alone.cachedPathFor('Alluer'), isNull);
  });

  test('a grey stand-in saved earlier is forgotten, real photos stay', () async {
    final dir = Directory.systemTemp.createTempSync('arion_artist_photos');
    addTearDown(() => dir.deleteSync(recursive: true));
    // The stand-in as YouTube Music sent it, and a photo of someone.
    final stock = File('${dir.path}/stock.jpg')..writeAsBytesSync(File('test/fixtures/youtube_artist_avatar.png').readAsBytesSync());
    final logo = File('${dir.path}/logo.jpg')..writeAsBytesSync(File('test/fixtures/jiosaavn_share_image.png').readAsBytesSync());
    final real = File('${dir.path}/real.jpg')..writeAsBytesSync([1, 2, 3, 4]);
    File('${dir.path}/index.json').writeAsStringSync(jsonEncode({
      'files': {'nobodyknown': 'stock.jpg', 'saavnlogo': 'logo.jpg', 'somebody': 'real.jpg', 'unknown': ''},
      'checked': {'nobodyknown': DateTime.now().millisecondsSinceEpoch, 'saavnlogo': 1, 'somebody': 1, 'unknown': 1},
    }));
    final s = ArtistImageService(YouTubeMusicSource(), lookups: [(_) async => null])..offline = true;
    await s.load(directory: dir);
    expect(s.cachedPathFor('Nobody Known'), isNull);
    expect(stock.existsSync(), isFalse);
    expect(s.cachedPathFor('Saavn Logo'), isNull);
    expect(logo.existsSync(), isFalse);
    expect(s.cachedPathFor('Somebody'), real.path);
    expect(real.existsSync(), isTrue);
    s.dispose();
  });

  test('YouTube Music’s grey stand-in is no photo, so the next lookup answers', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Map<String, dynamic> artist(String name, String url) => {
      'musicResponsiveListItemRenderer': {
        'flexColumns': [
          {'musicResponsiveListItemFlexColumnRenderer': {'text': {'runs': [{'text': name}]}}},
        ],
        'thumbnail': {'musicThumbnailRenderer': {'thumbnail': {'thumbnails': [{'url': url}]}}},
      },
    };
    final answers = <String, String>{
      'Nobody Known': 'https://www.gstatic.com/youtube/media/ytm/images/artist_avatar@1200.png?sqp=abc',
      'Somebody': 'https://yt3.googleusercontent.com/abc=w60-h60-p-l90-rj',
    };
    server.listen((request) async {
      final query = (jsonDecode(await utf8.decoder.bind(request).join()) as Map)['query'] as String;
      request.response
        ..write(jsonEncode({'contents': [artist(query, answers[query]!)]}))
        ..close();
    });
    final youtube = YouTubeMusicSource(api: 'http://127.0.0.1:${server.port}');
    expect(await youtube.artistImage('Nobody Known'), isNull);
    expect(await youtube.artistImage('Somebody'), 'https://yt3.googleusercontent.com/abc=w544-h544-p-l90-rj');
    expect(YouTubeMusicSource.isStockAvatar('https://www.gstatic.com/youtube/media/ytm/images/artist_avatar@400.png'), isTrue);
    expect(YouTubeMusicSource.isStockAvatar('https://yt3.googleusercontent.com/abc'), isFalse);
  });

  test('then the sources’ own artist pictures, for the exact name only', () async {
    final s = ArtistImageService(YouTubeMusicSource(), lookups: null)
      ..sources = () => [
        _Artists('down', () async => throw Exception('blocked')),
        _Artists('other', () async => [_artist('Someone Else', 'https://x/else.jpg'), _artist('Tyler, The Creator', null)]),
        _Artists('good', () async => [_artist('tyler the creator', 'https://x/tyler.jpg')]),
        _Artists('late', () async => [_artist('Tyler, The Creator', 'https://x/late.jpg')]),
      ];
    expect(await s.lookupsFor('Tyler, The Creator').last('Tyler, The Creator'), 'https://x/tyler.jpg');
    s.sources = () => [_Artists('one', () async => throw Exception('blocked')), _Artists('two', () async => const [])];
    expect(await s.lookupsFor('Nobody').last('Nobody'), isNull);
    s.sources = () => [_Artists('one', () async => throw Exception('blocked')), _Artists('two', () async => throw Exception('blocked'))];
    await expectLater(s.lookupsFor('Nobody').last('Nobody'), throwsException);
  });

  ArtistImageService service(List<Future<String?> Function(String)> lookups) => ArtistImageService(YouTubeMusicSource(), lookups: lookups);

  test('the first lookup with a photo wins and the rest are not asked', () async {
    final asked = <String>[];
    final s = service([
      (n) async { asked.add('a'); return 'https://a/$n'; },
      (n) async { asked.add('b'); return 'https://b/$n'; },
    ]);
    expect(await s.findUrl('X'), 'https://a/X');
    expect(asked, ['a']);
  });

  test('one with none or one that is down leaves the next to answer', () async {
    expect(await service([(_) async => null, (_) async => 'https://b/x']).findUrl('X'), 'https://b/x');
    expect(await service([(_) async => throw Exception('down'), (_) async => 'https://b/x']).findUrl('X'), 'https://b/x');
    expect(await service([(_) async => '', (_) async => 'https://b/x']).findUrl('X'), 'https://b/x');
  });

  test('no photo anywhere is an answer, but a failure with no photo is not', () async {
    expect(await service([(_) async => null, (_) async => null]).findUrl('X'), isNull);
    await expectLater(service([(_) async => throw Exception('down'), (_) async => null]).findUrl('X'), throwsException);
  });
}
