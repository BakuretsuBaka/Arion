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
  test('then the sources’ own artist pictures, for the exact name only', () async {
    final s = ArtistImageService(YouTubeMusicSource(), lookups: null)
      ..sources = () => [
        _Artists('down', () async => throw Exception('blocked')),
        _Artists('other', () async => [_artist('Someone Else', 'https://x/else.jpg'), _artist('Tyler, The Creator', null)]),
        _Artists('good', () async => [_artist('tyler the creator', 'https://x/tyler.jpg')]),
        _Artists('late', () async => [_artist('Tyler, The Creator', 'https://x/late.jpg')]),
      ];
    expect(await s.lookups.last('Tyler, The Creator'), 'https://x/tyler.jpg');
    s.sources = () => [_Artists('one', () async => throw Exception('blocked')), _Artists('two', () async => const [])];
    expect(await s.lookups.last('Nobody'), isNull);
    s.sources = () => [_Artists('one', () async => throw Exception('blocked')), _Artists('two', () async => throw Exception('blocked'))];
    await expectLater(s.lookups.last('Nobody'), throwsException);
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
