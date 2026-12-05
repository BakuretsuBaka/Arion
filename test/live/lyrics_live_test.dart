// Hits the real services. Run with: flutter test test/live --run-skipped
@Tags(['live'])
library;

import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('LRCLIB finds synced lyrics, also for a remaster title', () async {
    final dir = Directory.systemTemp.createTempSync('lyrics');
    final service = LyricsService(dir: () async => dir);
    final t = Track(
      id: 'test:paranoid',
      title: 'Paranoid (2012 Remaster)',
      artist: 'Black Sabbath',
      album: 'Paranoid',
      origin: TrackOrigin.saavn,
      duration: Duration(seconds: 169),
      uri: 'https://example.com/x.mp4',
    );
    final l = await service.get(t);
    expect(l?.synced, isNotNull);
    expect(l!.synced!.first.text, contains('woman'));
    // Second time it comes from disk.
    final again = await LyricsService(dir: () async => dir).get(t);
    expect(again?.synced?.length, l.synced!.length);
  });
}
