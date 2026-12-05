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
}
