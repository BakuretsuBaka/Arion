import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/sources/archive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final files = [
    {'name': 'one.mp3', 'format': 'VBR MP3', 'title': 'One', 'length': '120'},
  ];
  List<Track> tracks(Object? collection) => ArchiveSource.tracksOf(
        'made-up-item',
        {'title': 'Made Up Talks', 'creator': 'Some Host', 'collection': collection},
        files,
        fallbackTitle: 'x',
      );

  test('an item in the Podcasts collection gives episodes', () {
    for (final collection in [
      'podcasts',
      ['podcasts_miscellaneous', 'podcasts'],
    ]) {
      final t = tracks(collection).single;
      expect(t.isPodcast, isTrue);
      expect(t.hasFeed, isFalse);
      expect(t.origin, TrackOrigin.archive);
    }
    for (final collection in [null, 'audio', ['podcasts_miscellaneous']]) {
      expect(tracks(collection).single.isPodcast, isFalse);
    }
  });

  test('the search takes only, leaves out, or keeps the collection', () {
    expect(ArchiveSource.queryFor('made up', true), '(made up) AND mediatype:(audio) AND collection:podcasts');
    expect(ArchiveSource.queryFor('made up', false), '(made up) AND mediatype:(audio) AND NOT collection:podcasts');
    expect(ArchiveSource.queryFor('a (b)', null), r'(a \(b\)) AND mediatype:(audio)');
  });

  test('stays an episode when saved, copied or sent to another device', () {
    final t = tracks('podcasts').single;
    expect(Track.fromJson(t.toJson()).isPodcast, isTrue);
    expect(t.copyWith(path: '/tmp/one.mp3').isPodcast, isTrue);
    expect(trackFromExternalJson(t.toPortableJson())!.isPodcast, isTrue);
  });
}
