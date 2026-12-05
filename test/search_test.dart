import 'package:arion/ui/tabs/search_tab.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('interleave mixes sources evenly', () {
    expect(interleave([
      ['s1', 's2', 's3'],
      ['m1'],
      ['a1', 'a2'],
    ]), ['s1', 'm1', 'a1', 's2', 'a2', 's3']);
  });

  test('relevance puts the searched artist above loose matches', () {
    final songs = [('Starboy', 'The Weeknd'), ('Get Lucky', 'Daft Punk'), ('Daft Punk', 'Pentatonix'), ('Around the World', 'Daft Punk')];
    final ranked = rank('daft punk', songs, (s) => s);
    expect(ranked.first, ('Daft Punk', 'Pentatonix')); // exact title
    expect(ranked.sublist(1, 3), [('Get Lucky', 'Daft Punk'), ('Around the World', 'Daft Punk')]);
    expect(ranked.last, ('Starboy', 'The Weeknd'));
    expect(relevance('daft punk', 'Daft Punk', ''), 100);
  });
}
