import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('songs loaded ahead: one unless set, from 0 to 10', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect(settings.preloadSongs, 1);
    settings.preloadSongs = 0;
    expect(settings.preloadSongs, 0);
    settings.preloadSongs = 25;
    expect(settings.preloadSongs, SettingsService.preloadMost);
  });
}
