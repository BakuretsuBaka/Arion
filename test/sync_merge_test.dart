import 'package:arion/services/sync_merge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a side that knows nothing of lyrics or rejected suggestions removes none', () {
    const key = 'lyrics:saavn:one', no = 'smartno:["a","b"]';
    final had = <String, Object?>{key: {'shift': 1500}, no: true};
    expect(merge3(had, had, {}), had);
    expect(merge3(had, {}, had), had);
    // A change still goes through, also a choice taken back.
    final back = <String, Object?>{key: <String, Object?>{}, no: true};
    expect(merge3(had, back, {}), back);
    expect(merge3(had, had, back), back);
    expect(merge3({}, {}, had), had);
    // Anything else a side left out is removed.
    expect(merge3({'like:a': 1}, {'like:a': 1}, {}), isEmpty);
  });
}
