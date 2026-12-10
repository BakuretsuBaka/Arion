import 'package:arion/core/track.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track t(TrackOrigin origin, String? albumId, [String id = '1']) =>
      Track(id: id, title: 't', artist: 'a', album: 'x', origin: origin, albumId: albumId);

  test('an album opened from a song has a link where its source has a page', () {
    expect(albumLink([t(TrackOrigin.youtube, 'MPREb_abc')]), 'https://music.youtube.com/browse/MPREb_abc');
    expect(albumLink([t(TrackOrigin.saavn, '-iNdCmFNV9o_')]), 'https://www.jiosaavn.com/album/album/-iNdCmFNV9o_');
    expect(albumLink([t(TrackOrigin.musify, '/release/x-1')]), 'https://musify.club/release/x-1');
    expect(albumLink([t(TrackOrigin.saavn, '1139549')]), isNull);
    expect(albumLink([t(TrackOrigin.mailru, null)]), isNull);
    expect(albumLink([t(TrackOrigin.youtube, 'MPREb_abc'), t(TrackOrigin.youtube, 'MPREb_def', '2')]), isNull);
    expect(albumLink([]), isNull);
  });
}
