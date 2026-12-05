@Tags(['live'])
library;

import 'package:arion/sources/archive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('loads every song of an archive.org item', () async {
    final tracks = await ArchiveSource().item('ParadiseWaits10511GratefulDeadWednesdayAbbeyPub');
    expect(tracks.length, greaterThan(5));
    expect(tracks.every((t) => t.albumId == 'ParadiseWaits10511GratefulDeadWednesdayAbbeyPub'), isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
