import 'package:arion/ui/widgets/waveform_track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A 300 wide track has 100 bars: 2 wide, each followed by a gap of 1.
  double fill(double at, {bool rtl = false}) => WaveformTrackShape.filled(at, 300, rightToLeft: rtl);

  test('the fill never rests in a gap between bars', () {
    for (var at = 0.0; at < 299; at += 0.25) {
      expect(fill(at) % 3, lessThan(2), reason: '$at');
      expect((fill(at) - at).abs(), lessThanOrEqualTo(1), reason: '$at');
      // It keeps moving, at most a gap at once.
      expect(fill(at + 0.25) - fill(at), inExclusiveRange(0, 1.3), reason: '$at');
    }
    expect(fill(0), 0);
    expect(fill(300), 300);
  });

  test('right to left, the gap is on the other side of the bar', () {
    expect(fill(0, rtl: true), 1);
    expect(fill(1.5, rtl: true), 2);
    expect(fill(300, rtl: true), 300);
  });
}
