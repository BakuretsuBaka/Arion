import 'package:arion/core/queue_summary.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const song = Duration(minutes: 32, seconds: 12);
  test('counts repeats and displays hours', () {
    expect(queueSummary([song, song]), '2 · 1:04:24');
  });
  test('marks partial times and omits unavailable totals', () {
    expect(queueSummary([null, song]), '2 · 32:12+');
    expect(queueSummary([Duration.zero, null]), '2');
    expect(queueSummary([]), '0');
  });
}
