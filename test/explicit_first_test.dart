import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/explicit_first.dart';
import 'package:flutter_test/flutter_test.dart';

Track _song(String id, String title, {bool explicit = false, int seconds = 200, TrackOrigin origin = TrackOrigin.youtube}) => Track(
    id: id, title: title, artist: 'The Night Ferries', origin: origin, explicit: explicit, duration: Duration(seconds: seconds), uri: id);

void main() {
  ExplicitFirst first(List<Track> found, {bool on = true}) =>
      ExplicitFirst(enabled: () => on, searches: () => [(_) async => found]);
  Future<String?> find(ExplicitFirst f, Track t) async => (await f.find(t, RequestCancellation()))?.id;

  test('the explicit copy of the same recording is used', () async {
    final found = [
      _song('remix', 'Lanterns (Remix)', explicit: true),
      _song('long', 'Lanterns', explicit: true, seconds: 260),
      _song('clean', 'Lanterns'),
      _song('other', 'Lanterns', explicit: true, origin: TrackOrigin.saavn),
      _song('own', 'Lanterns (Explicit)', explicit: true),
    ];
    expect(await find(first(found), _song('s', 'Lanterns (Clean)')), 'own');
  });

  test('without a marked copy, when already explicit or switched off, the song stays', () async {
    final clean = [_song('clean', 'Lanterns')];
    expect(await find(first(clean), _song('s', 'Lanterns')), isNull);
    final marked = [_song('x', 'Lanterns', explicit: true)];
    expect(await find(first(marked), _song('s', 'Lanterns', explicit: true)), isNull);
    expect(await find(first(marked, on: false), _song('s', 'Lanterns')), isNull);
  });
}
