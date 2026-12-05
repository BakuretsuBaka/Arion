@Tags(['live'])
library;

import 'package:arion/sources/radio_browser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  final radio = RadioBrowser();

  test('popular stations in a country have streams that answer', () async {
    final list = await radio.popular('DE');
    expect(list.length, greaterThan(20));
    expect(list.every((t) => t.isRadio && t.uri!.startsWith('http')), isTrue);
    // The top station's stream actually sends audio.
    final req = http.Request('GET', Uri.parse(list.first.uri!));
    final res = await http.Client().send(req).timeout(const Duration(seconds: 15));
    expect(res.statusCode, 200);
    expect(res.headers['content-type'] ?? '', anyOf(contains('audio'), contains('mpegurl'), contains('octet')));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('genres, search and countries', () async {
    expect((await radio.genre('jazz', countryCode: 'DE')).length, greaterThan(10));
    expect((await radio.search('swr3')).any((t) => t.title.toLowerCase().contains('swr3')), isTrue);
    final countries = await radio.countries();
    expect(countries.any((c) => c.code == 'DE'), isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
