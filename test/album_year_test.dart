import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/deezer_catalog.dart';
import 'package:arion/ui/collection_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track t(int? year) => Track(id: '$year', title: 'Song', artist: 'Band', album: 'Record', origin: TrackOrigin.youtube, year: year);

  test('the year most songs name, else the earlier one', () {
    expect(albumYear([t(2026), t(2026), t(null)]), 2026);
    expect(albumYear([t(1999), t(2026), t(2026)]), 2026);
    expect(albumYear([t(2026), t(1999)]), 1999);
    expect(albumYear([t(null)]), isNull);
    expect(albumYear(const []), isNull);
  });

  DeezerCatalog catalog(String albumTitle) => DeezerCatalog(
    get: (uri) async => uri.path == '/search'
        ? jsonEncode({
            'data': [
              {'title': 'Song', 'artist': {'name': 'Band'}, 'album': {'id': 7, 'title': albumTitle}},
            ],
          })
        : jsonEncode({'id': 7, 'release_date': '1988-03-21'}),
  );

  test('a source without years gets it from the catalog', () async {
    expect(await catalog('Record').yearOf(t(null)), 1988);
  });

  test('never the year of a differently named release', () async {
    expect(await catalog('Greatest Hits').yearOf(t(null)), isNull);
  });
}
