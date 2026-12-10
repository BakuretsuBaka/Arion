import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('sources keep the order you arranged, new ones at the end', () async {
    SharedPreferences.setMockInitialValues({});
    final s = SettingsService(await SharedPreferences.getInstance());
    const all = ['saavn', 'youtube', 'mailru'];
    expect(s.inSourceOrder(all, (x) => x), all);
    s.setSourceOrder(['mailru', 'saavn', 'youtube']);
    expect(s.inSourceOrder([...all, 'audius'], (x) => x), ['mailru', 'saavn', 'youtube', 'audius']);
    expect(s.inSourceOrder(['youtube', 'mailru'], (x) => x), ['mailru', 'youtube']);
    expect(s.exportPortable()['sourceOrder'], ['mailru', 'saavn', 'youtube']);
  });
}
