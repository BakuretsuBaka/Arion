import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('covers are looked up until that is switched off', () async {
    SharedPreferences.setMockInitialValues({});
    expect(SettingsService(await SharedPreferences.getInstance()).lookupCovers, isTrue);
    SharedPreferences.setMockInitialValues({'lookupCovers': false});
    expect(SettingsService(await SharedPreferences.getInstance()).lookupCovers, isFalse);
  });

  test('smart shuffle is on until that is switched off', () async {
    SharedPreferences.setMockInitialValues({});
    expect(SettingsService(await SharedPreferences.getInstance()).smartShuffle, isTrue);
    SharedPreferences.setMockInitialValues({'smartShuffle': false});
    expect(SettingsService(await SharedPreferences.getInstance()).smartShuffle, isFalse);
  });

  test('a backup restores the playback speeds', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    settings.importPortable({'musicSpeed': 1.25, 'podcastSpeed': 2});
    expect([settings.musicSpeed, settings.podcastSpeed], [1.25, 2.0]);
  });

  test('every setting a backup holds is also restored from one', () {
    expect(SettingsService.unchecked, isEmpty);
  });
}
