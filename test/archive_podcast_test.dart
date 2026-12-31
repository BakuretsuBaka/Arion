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
    // Music has the MP3 of a song that has one.
    expect([for (final t in of('audio')) t.id.split('/').last], ['a.m4b', 'b.mp3', 'c.m4a']);
  });

  test('a song that is only there in another format joins the MP3s, none twice', () {
    List<String> of(List<Map<String, dynamic>> files) =>
        [for (final t in ArchiveSource.tracksOf('item', const {'creator': 'Host'}, files, fallbackTitle: 'x')) t.id.substring('archive:item/'.length)];
    final mixed = [
      {'name': '01 A.mp3', 'source': 'original', 'format': 'VBR MP3', 'title': 'A', 'length': '200.5'},
      {'name': '02 B.flac', 'source': 'original', 'format': 'Flac', 'title': 'B', 'length': '180'},
      {'name': '02 B.ogg', 'source': 'derivative', 'original': '02 B.flac', 'format': 'Ogg Vorbis', 'title': 'B', 'length': '180'},
      {'name': 'making of.mp4', 'source': 'original', 'format': 'MPEG4'},
    ];
    expect(of(mixed), ['01 A.mp3', '02 B.flac']);
    expect(of([...mixed, {'name': '02 B.mp3', 'source': 'derivative', 'original': '02 B.flac', 'format': 'VBR MP3', 'title': 'B', 'length': '3:00'}]), ['01 A.mp3', '02 B.mp3']);
    // Each song uploaded as both, in folders or under other names.
    expect(of([
      {'name': 'mp3/01 A.mp3', 'source': 'original', 'format': 'VBR MP3', 'length': '200'},
      {'name': 'flac/01 A.flac', 'source': 'original', 'format': 'Flac', 'length': '3:20'},
      {'name': 'mp3/two.mp3', 'source': 'original', 'format': 'VBR MP3', 'title': 'Two'},
      {'name': 'flac/host-02-two.flac', 'source': 'original', 'format': 'Flac', 'title': 'Two'},
    ]), ['mp3/01 A.mp3', 'mp3/two.mp3']);
    // Two discs that number their songs alike.
    expect(of([
      {'name': 'cd1/01.mp3', 'source': 'original', 'format': 'VBR MP3', 'length': '200'},
      {'name': 'cd2/01.flac', 'source': 'original', 'format': 'Flac', 'length': '100'},
    ]), ['cd1/01.mp3', 'cd2/01.flac']);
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
