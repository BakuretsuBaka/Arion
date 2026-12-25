@Tags(['live'])
library;

import 'package:arion/sources/musify.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('finds a large cover for a known song, and none for nonsense', () async {
    final url = await MusifySource.sharperCover('Daft Punk', 'Get Lucky', 'Random Access Memories');
    expect(url, isNotNull);
    expect(url, contains('1000x1000bb'));
    expect(await MusifySource.sharperCover('Zzqx Nobody Qq', 'Zzzz Not A Song Qq', 'Qq'), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
