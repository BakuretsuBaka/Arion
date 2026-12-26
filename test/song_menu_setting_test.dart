import 'package:arion/core/song_menu.dart';
import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<SettingsService> settings(Map<String, Object> stored) async {
    SharedPreferences.setMockInitialValues(stored);
    return SettingsService(await SharedPreferences.getInstance());
  }

  test('everything is in the song menu until unticked', () async {
    final s = await settings({});
    expect(s.songMenuHidden, isEmpty);
    s.setInSongMenu('credits', false);
    s.setInSongMenu('cover', false);
    s.setInSongMenu('cover', true);
    expect(s.songMenuHidden, {'credits'});
  });

  test('the old music video switch carries over, until ticked again', () async {
    final s = await settings({'musicVideoButton': false});
    expect(s.songMenuHidden, {'musicVideo'});
    s.setInSongMenu('musicVideo', true);
    expect(s.songMenuHidden, isEmpty);
    expect(songMenuEntries, contains('musicVideo'));
  });
}
