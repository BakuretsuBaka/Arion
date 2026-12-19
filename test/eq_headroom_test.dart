import 'package:arion/core/eq_headroom.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('moves boosts down without modifying the preset', () {
    const rock = [4, 2, -2, 2, 4];
    expect(removeEqBoosts(rock), [0, -2, -6, -2, 0]);
  });
  test('respects slider limits and is stable on repeated use', () {
    final lowered = removeEqBoosts([12, -12, 0, 1, 2]);
    expect(lowered, [0, -12, -12, -11, -10]);
    expect(removeEqBoosts(lowered), lowered);
    expect(removeEqBoosts([-1, -2]), [-1, -2]);
  });
}
