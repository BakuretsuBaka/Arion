import 'package:arion/sources/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('a reload asks the Internet Archive again', () async {
    var asked = 0;
    // The shared client is made on first use, here with a made-up server.
    await http.runWithClient(() async {
      final source = ArchiveSource();
      await source.search('made up');
      await source.search('made up');
      await source.searchPodcasts('made up');
      await source.searchPodcasts('made up');
      expect(asked, 2);
      source.forget();
      await source.search('made up');
      await source.searchPodcasts('made up');
      expect(asked, 4);
    }, () => MockClient((_) async {
          asked++;
          return http.Response('{"response":{"docs":[]}}', 200);
        }));
  });
}
