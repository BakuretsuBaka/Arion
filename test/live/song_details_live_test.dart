// Real album and cover lookups for downloads.
// Run with: flutter test test/live/song_details_live_test.dart --run-skipped
@Tags(['live'])
library;

import 'package:arion/services/song_details.dart';
import 'package:arion/sources/mailru.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (name, source) in <(String, OnlineSource Function())>[('Mail.ru', MailRuSource.new), ('Musify', MusifySource.new)]) {
    test('$name songs get their album and cover', () async {
      final musify = MusifySource();
      final details = SongDetails(musify: musify);
      var named = 0;
      // The test checks a few real results; some uploads match nothing.
      final songs = (await source().search('daft punk get lucky')).map((r) => r.track).nonNulls.take(4).toList();
      for (final t in songs) {
        final full = await details.complete(t);
        if (full.album != t.album || full.artUrl != t.artUrl) named++;
        // ignore: avoid_print
        print('$name: ${t.artist} - ${t.title} -> ${full.album} (${full.year}) ${Uri.tryParse(full.artUrl ?? '')?.host}');
      }
      expect(named, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
