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
      expect(t.showFeed, 'https://archive.org/details/made-up-item');
      expect(t.origin, TrackOrigin.archive);
    }
    for (final collection in [null, 'audio', ['podcasts_miscellaneous']]) {
      expect(tracks(collection).single.isPodcast, isFalse);
    }
  });

  test('every format is an episode, once, newest first', () {
    final mixed = [
      {'name': 'a.m4b', 'source': 'original', 'mtime': '10'},
      {'name': 'b.m4a', 'source': 'original', 'mtime': '20'},
      {'name': 'b.mp3', 'source': 'derivative', 'original': 'b.m4a', 'format': 'VBR MP3', 'mtime': '900'},
      {'name': 'c.m4a', 'source': 'original', 'mtime': '30'},
      {'name': 'c.m4b', 'source': 'original', 'mtime': '31'},
    ];
    List<Track> of(String collection) => ArchiveSource.tracksOf('item', {'collection': collection, 'creator': 'Host'}, mixed, fallbackTitle: 'x');
    final episodes = ArchiveSource.newestFirst(of('podcasts'), mixed);
    expect([for (final t in episodes) t.id.split('/').last], ['c.m4a', 'b.mp3', 'a.m4b']);
    // Music keeps to the MP3s it has.
    expect(of('audio').single.id, 'archive:item/b.mp3');
  });

  test('a followed item is known by its page', () {
    expect(ArchiveSource.itemOfPage(ArchiveSource.pageOf('made-up-item')), 'made-up-item');
    expect(ArchiveSource.itemOfPage('https://example.org/details/x'), isNull);
    expect(ArchiveSource.itemOfPage('https://archive.org/download/x/y.mp3'), isNull);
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
