import 'package:arion/core/track.dart';
import 'package:arion/ui/widgets/song_selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track t(String id) => Track(id: id, title: id, artist: 'Band', origin: TrackOrigin.saavn);
  final songs = [for (final id in ['a', 'b', 'c', 'd', 'e']) t(id)];
  Selection fresh() => Selection()..tracks = songs;
  List<String> chosen(Selection s) => [for (final x in s.chosen) x.id];

  test('a plain click plays and lets go of what was picked', () {
    final s = fresh();
    expect(s.click(songs[0], toggle: true, range: false), isTrue);
    expect(s.click(songs[1], toggle: false, range: false), isFalse);
    expect(s.isEmpty, isTrue);
  });

  test('⌘-click adds and removes; Shift-click takes a run, either way round', () {
    final s = fresh();
    s.click(songs[3], toggle: true, range: false);
    s.click(songs[1], toggle: false, range: true);
    expect(chosen(s), ['b', 'c', 'd']);
    s.click(songs[2], toggle: true, range: false);
    expect(chosen(s), ['b', 'd']);
    s.click(songs[4], toggle: false, range: true);
    expect(chosen(s), ['c', 'd', 'e']);
  });
}
