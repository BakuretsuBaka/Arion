import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/artwork_cache.dart';
import 'package:arion/services/cover_backfill.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

const catalogUrl = 'https://is1-ssl.mzstatic.com/image/100x100bb.jpg';
const largeUrl = 'https://is1-ssl.mzstatic.com/image/600x600bb.jpg';
const downloadUrl = 'https://example.invalid/saved-cover.png';
final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABVKMcJwAAAABJRU5ErkJggg==',
);

Map<String, Object> match(CoverTags tags) => {
  'kind': 'song',
  'trackName': tags.title!,
  'artistName': tags.artist!,
  'collectionName': tags.album!,
  'trackTimeMillis': tags.duration!.inMilliseconds,
  'trackNumber': tags.trackNumber!,
  'discNumber': tags.discNumber!,
  'trackId': 12,
  'collectionId': 34,
  'artworkUrl100': catalogUrl,
};

CoverCatalog catalog(List<Map<String, Object>> results) => CoverCatalog(
  request: (_) async => http.Response(jsonEncode({'results': results}), 200),
);

class FixtureArtwork extends ArtworkCache {
  FixtureArtwork(super.directory, this.cover);
  final File cover;

  @override
  Future<void> cache(String? url, {bool forDisplay = false}) async {}

  @override
  String? pathFor(String? url, {bool verify = true}) =>
      url == largeUrl || url == downloadUrl ? cover.path : null;
}

void main() {
  late Directory directory;
  late File audio;
  late CoverTags tags;
  late FixtureArtwork artwork;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('arion-cover-backfill');
    addTearDown(() => directory.delete(recursive: true));
    audio = await File(
      'test/fixtures/cover_backfill.m4a',
    ).copy('${directory.path}/fixture.m4a');
    tags = (await TrackMetadata.missingCoverTags(audio.path))!;
    final cover = await File('${directory.path}/cover.png').writeAsBytes(png);
    artwork = FixtureArtwork(directory, cover);
    addTearDown(artwork.dispose);
  });

  test('an exact catalog release is embedded once in a local M4A', () async {
    var lookups = 0;
    final service = CoverBackfill(
      artwork,
      catalog: CoverCatalog(
        request: (uri) async {
          lookups++;
          expect(uri.queryParameters['term'], 'Example Artist Signal (Studio)');
          return http.Response(
            jsonEncode({
              'results': [match(tags)],
            }),
            200,
          );
        },
      ),
    );
    final files = [(path: audio.path, download: null)];
    expect((await service.run(files)).added, 1);
    expect(readMetadata(audio, getImage: true).pictures.single.bytes, png);
    final after = await audio.readAsBytes();
    expect((await service.run(files)).added, 0);
    expect(lookups, 1);
    expect(await audio.readAsBytes(), after);
  });

  test(
    'similar titles, wrong releases, durations, and ambiguous results are skipped',
    () async {
      final candidate = match(tags);
      final original = await audio.readAsBytes();
      final ignored = await CoverBackfill(
        artwork,
        catalog: catalog([
          {...candidate, 'trackName': 'Signal'},
          {...candidate, 'artistName': 'Example Artist & Guest'},
          {...candidate, 'collectionName': 'Example Release (Deluxe)'},
          {
            ...candidate,
            'trackTimeMillis': tags.duration!.inMilliseconds + 1001,
          },
          {...candidate, 'trackNumber': 9},
          {...candidate, 'discNumber': 9},
        ]),
      ).run([(path: audio.path, download: null)]);
      expect(ignored.added, 0);
      final ambiguous = await CoverBackfill(
        artwork,
        catalog: catalog([
          candidate,
          {...candidate, 'collectionId': 77},
        ]),
      ).run([(path: audio.path, download: null)]);
      expect(ambiguous.added, 0);
      expect(await audio.readAsBytes(), original);
      expect(readMetadata(audio, getImage: true).pictures, isEmpty);
    },
  );

  test('an existing download uses its own cached cover offline', () async {
    artwork.offline = true;
    final track = Track(
      id: 'download',
      title: 'Saved track',
      origin: TrackOrigin.saavn,
      artUrl: downloadUrl,
    );
    final service = CoverBackfill(
      artwork,
      catalog: CoverCatalog(
        request: (_) async => throw StateError('Unexpected lookup'),
      ),
    );
    final progress = await service.run([
      (path: audio.path, download: null),
      (path: audio.path, download: track),
    ]);
    expect(progress, (checked: 1, total: 1, added: 1, failed: 0));
    expect(readMetadata(audio, getImage: true).pictures.single.bytes, png);
  });

  test('activity during lookup defers a background write', () async {
    var idle = true;
    final original = await audio.readAsBytes();
    final service = CoverBackfill(
      artwork,
      catalog: CoverCatalog(
        request: (_) async {
          idle = false;
          return http.Response(
            jsonEncode({
              'results': [match(tags)],
            }),
            200,
          );
        },
      ),
    );
    expect(
      await service.process((
        path: audio.path,
        download: null,
      ), canProceed: () => idle),
      CoverBackfillOutcome.deferred,
    );
    expect(await audio.readAsBytes(), original);
  });

  test('changing tags after lookup blocks the write', () async {
    await TrackMetadata.write(
      audio.path,
      title: 'Different title',
      artist: tags.artist!,
      album: tags.album!,
    );
    expect(
      await TrackMetadata.embedCover(audio.path, png, expected: tags),
      isFalse,
    );
    expect(readMetadata(audio, getImage: true).pictures, isEmpty);
  });
}
