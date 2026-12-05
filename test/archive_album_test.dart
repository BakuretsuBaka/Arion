import 'package:arion/core/track.dart';
import 'package:arion/sources/archive.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track song({String id = 'archive:GratefulDead1977/gd77-05-08d1t01.mp3', String? albumId}) =>
      Track(id: id, title: 'x', artist: 'y', album: 'z', origin: TrackOrigin.archive, albumId: albumId);

  test('an archive.org song knows its item, also without albumId', () {
    expect(ArchiveSource.itemOf(song()), 'GratefulDead1977');
    expect(ArchiveSource.itemOf(song(id: 'saavn:abc')), isNull);
  });

  test('archive.org songs open their whole item as the album', () {
    final sources = <OnlineSource>[ArchiveSource()];
    expect(fullAlbumLoader(sources, song()), isNotNull);
    expect(fullAlbumLoader(sources, song(albumId: 'other')), isNotNull);
    expect(fullAlbumLoader(sources, song(id: 'archive:broken')), isNull);
  });
}
