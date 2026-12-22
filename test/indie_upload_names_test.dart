import 'package:arion/sources/audius.dart';
import 'package:arion/sources/bandcamp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Audius and Bandcamp titles name the artist like other uploads', () {
    final audius = AudiusSource.track({'id': 'abc', 'title': 'Some Band - A Song', 'user': {'name': 'a label'}})!;
    expect((audius.artist, audius.title, audius.album), ('Some Band', 'A Song', 'A Song'));
    final plain = AudiusSource.track({'id': 'abd', 'title': 'A Song', 'user': {'name': 'a label'}})!;
    expect((plain.artist, plain.title), ('a label', 'A Song'));

    Map<String, dynamic> song(int id, String title, [String? artist]) =>
        {'track_id': id, 'title': title, 'artist': artist, 'title_link': '/track/$id', 'file': {'mp3-128': 'x'}};
    final tracks = BandcampSource.tracksOf({
      'artist': 'The Label',
      'item_type': 'album',
      'current': {'title': 'Sampler'},
      'trackinfo': [song(1, 'Some Band - One'), song(2, 'Other - Two', 'Other'), song(3, 'Three')],
    }, 'https://label.bandcamp.com/album/sampler');
    expect([for (final t in tracks) (t.artist, t.title, t.album)],
        [('Some Band', 'One', 'Sampler'), ('Other', 'Two', 'Sampler'), ('The Label', 'Three', 'Sampler')]);
  });
}
