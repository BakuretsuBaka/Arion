import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/services/direct_download.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _cookie = 'logged-in-user=u; logged-in-sig=s';

/// Answers like archive.org: the download address sends you on to one of
/// its servers, which wants the login.
Future<(File, List<(String, String?)>)> _download(String redirectTo) async {
  final staging = await Directory.systemTemp.createTemp('arion_archive');
  addTearDown(() => staging.delete(recursive: true));
  final seen = <(String, String?)>[];
  final client = MockClient.streaming((request, body) async {
    seen.add((request.url.host, request.headers['Cookie']));
    if (request.url.host == 'archive.org') {
      expect(request.followRedirects, isFalse);
      return http.StreamedResponse(const Stream.empty(), 302, headers: {'location': redirectTo});
    }
    return http.StreamedResponse(Stream.value([1, 2, 3]), 200, contentLength: 3);
  });
  final file = await downloadDirect(
    const ResolvedStream('https://archive.org/download/item/song.mp3', {'Cookie': _cookie}),
    staging,
    'mp3',
    RequestCancellation(),
    (_) {},
    client: client,
  );
  return (file, seen);
}

void main() {
  test('the archive.org login follows the download to its server', () async {
    final (file, seen) = await _download('https://ia800.us.archive.org/1/items/item/song.mp3');
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(seen, [('archive.org', _cookie), ('ia800.us.archive.org', _cookie)]);
  });

  test('the login never goes anywhere else', () async {
    final (_, seen) = await _download('https://example.com/song.mp3');
    expect(seen.last, ('example.com', null));
  });
}
