import 'package:arion/core/track.dart';
import 'package:arion/services/song_details.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track t(String id, {String? art}) => Track(id: id, title: 'skin', artist: 'xxxtentacion', origin: TrackOrigin.mailru, artUrl: art);

  test('a song no catalog knows, with no picture of its own, gets the artist photo', () async {
    final asked = <String>[];
    final details = SongDetails(
      get: (_) async => '{"data": [], "results": []}',
      spacing: Duration.zero,
      artistPhoto: (name) async {
        asked.add(name);
        return 'https://example.com/photo.jpg';
      },
    );
    expect(await details.listCover(t('1')), 'https://example.com/photo.jpg');
    expect(details.knownCover(t('1')), 'https://example.com/photo.jpg');
    // Mail.ru's own artist picture stays.
    expect(await details.listCover(t('2', art: 'https://example.com/x/_avatarbig')), isNull);
    expect(asked, ['xxxtentacion']);
  });
}
