import 'dart:io';

import 'package:arion/services/hls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('arion_hls_test'));
  tearDown(() => dir.delete(recursive: true));

  test('joins chunks in playlist order even when they arrive out of order', () async {
    const count = 40;
    final client = MockClient((r) async {
      final path = r.url.path;
      if (path.endsWith('.m3u8')) {
        return http.Response(['#EXTM3U', for (var i = 0; i < count; i++) ...['#EXTINF:1,', 'c$i.ts']].join('\n'), 200);
      }
      final i = int.parse(RegExp(r'c(\d+)').firstMatch(path)![1]!);
      // Later chunks answer sooner, so they finish out of order.
      await Future.delayed(Duration(milliseconds: (count - i) % 7));
      return http.Response.bytes([i], 200);
    });
    final path = await HlsFlattener(dir, client: client).flatten('https://cdn.invalid/a/list.m3u8');
    expect(await File(path).readAsBytes(), [for (var i = 0; i < count; i++) i]);
  });

  test('a chunk that keeps failing fails the whole stream and leaves no file', () async {
    final client = MockClient((r) async {
      if (r.url.path.endsWith('.m3u8')) {
        return http.Response(['#EXTM3U', for (var i = 0; i < 30; i++) 'c$i.ts'].join('\n'), 200);
      }
      return r.url.path.endsWith('c3.ts') ? http.Response('', 500) : http.Response.bytes([1], 200);
    });
    await expectLater(HlsFlattener(dir, client: client).flatten('https://cdn.invalid/b/list.m3u8'),
        throwsA(isA<HttpException>()));
    expect(dir.listSync().whereType<File>().where((f) => !f.path.endsWith('.part')), isEmpty);
    expect(dir.listSync().whereType<File>(), isEmpty);
  });

  test('a layout it cannot join is refused instead of made into a broken song', () async {
    for (final list in [
      ['#EXTM3U', '#EXT-X-MAP:URI="init.mp4"', '#EXT-X-BYTERANGE:100@0', 'big.m4s', '#EXT-X-BYTERANGE:100@100', 'big.m4s'],
      ['#EXTM3U', '#EXT-X-MAP:URI="a.mp4"', 'a1.m4s', '#EXT-X-MAP:URI="b.mp4"', 'b1.m4s'],
    ]) {
      final client = MockClient((r) async => r.url.path.endsWith('.m3u8') ? http.Response(list.join('\n'), 200) : http.Response.bytes([1], 200));
      await expectLater(HlsFlattener(dir, client: client).flatten('https://cdn.invalid/c/list.m3u8'), throwsA(isA<HttpException>()));
    }
    expect(dir.listSync(), isEmpty);
  });
}
