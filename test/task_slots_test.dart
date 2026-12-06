import 'package:arion/services/downloads.dart';
import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('never runs more than the allowed number at once, and finishes them all', () async {
    final slots = TaskSlots(3, gap: const Duration(milliseconds: 20));
    var running = 0, peak = 0;
    final done = <int>[];
    await Future.wait([
      for (var i = 0; i < 12; i++)
        slots.run(() async {
          peak = running + 1 > peak ? running + 1 : peak;
          running++;
          await Future<void>.delayed(const Duration(milliseconds: 15));
          running--;
          done.add(i);
          return i;
        }),
    ]);
    expect(done.length, 12);
    expect(peak, lessThanOrEqualTo(3));
  });

  test('a failing task still frees its slot', () async {
    final slots = TaskSlots(1);
    await expectLater(slots.run<void>(() async => throw Exception('x')), throwsException);
    expect(await slots.run(() async => 5), 5);
  });

  test('Liked Songs are not downloaded unless switched on', () async {
    SharedPreferences.setMockInitialValues({});
    final s = SettingsService(await SharedPreferences.getInstance());
    expect(s.downloadLiked, isFalse);
    s.downloadLiked = true;
    expect(s.downloadLiked, isTrue);
  });
}
