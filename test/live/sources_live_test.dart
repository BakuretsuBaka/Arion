// Hits the real services. Run with: flutter test test/live
@Tags(['live'])
library;

import 'package:arion/sources/archive.dart';
import 'package:arion/sources/lucida.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/saavn.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('saavn search returns playable tracks', () async {
    final r = await SaavnSource().search('believer');
    expect(r, isNotEmpty);
    final uri = r.first.track!.uri!;
    expect(uri, contains('_320.mp4'));
    final head = await httpClient.head(Uri.parse(uri));
    expect(head.statusCode, 200);
    // ignore: avoid_print
    print('saavn: ${r.length} • ${r.first.title} — ${r.first.subtitle}');
  });

  test('saavn album search + full album', () async {
    final src = SaavnSource();
    final albums = await src.searchAlbums('evolve imagine dragons');
    expect(albums, isNotEmpty);
    final tracks = await src.expand(albums.first);
    expect(tracks.length, greaterThan(5));
    expect(tracks.every((t) => t.album == tracks.first.album && t.albumId != null), isTrue);
    // ignore: avoid_print
    print('saavn album: ${albums.first.title} -> ${tracks.length} tracks');
  });

  test('archive search + expand', () async {
    final src = ArchiveSource();
    final r = await src.search('jazz');
    expect(r, isNotEmpty);
    final tracks = await src.expand(r.first);
    expect(tracks, isNotEmpty);
    // ignore: avoid_print
    print('archive: ${r.length} items • ${r.first.title} -> ${tracks.length} tracks, ${tracks.first.uri}');
  });

  test('musify search', () async {
    final r = await MusifySource().search('believer');
    expect(r, isNotEmpty);
    // ignore: avoid_print
    print('musify: ${r.length} • ${r.first.title} — ${r.first.subtitle} • ${r.first.pageUrl}');
  });

  test('lucida links', () async {
    final r = await LucidaSource().search('believer');
    expect(r.first.pageUrl, startsWith('https://lucida.to/search?'));
  });
}
