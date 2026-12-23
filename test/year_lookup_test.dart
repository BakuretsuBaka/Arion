import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/deezer_catalog.dart';
import 'package:arion/services/year_lookup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a refused or failed request is asked again, an answer is kept', () async {
    var mode = 'quota', asked = 0;
    final deezer = DeezerCatalog(get: (uri) async {
      asked++;
      if (mode == 'down') throw const SocketException('no network');
      if (mode == 'quota') return '{"error":{"code":4,"message":"Quota limit exceeded"}}';
      return uri.path == '/search'
          ? '{"data":[{"title":"Song","artist":{"name":"Band"},"duration":200,"album":{"id":7,"title":"Record"}}]}'
          : '{"release_date":"2018-03-02"}';
    });
    final dir = await Directory.systemTemp.createTemp('arion_years');
    final years = YearLookup(File('${dir.path}/years.json'), deezer: deezer);
    final t = Track(id: 's', title: 'Song', artist: 'Band', album: 'Record', duration: const Duration(seconds: 200), origin: TrackOrigin.local);

    await years.ensure(t);
    mode = 'down';
    await years.ensure(t);
    expect(years.of(t), isNull);
    mode = 'fine';
    await years.ensure(t);
    expect(years.of(t), 2018);
    final before = asked;
    await years.ensure(t);
    expect(asked, before);

    years.dispose();
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // A save may still be writing.
    }
  });
}
