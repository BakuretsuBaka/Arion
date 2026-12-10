import 'package:arion/ui/widgets/settings_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('settings are found by their words or their section', () {
    const playback = SettingsHeader('Playback'), backup = SettingsHeader('Backup');
    const gapless = ListTile(title: Text('Gapless playback'), subtitle: Text('Without a pause'));
    final lyrics = SwitchListTile(title: const Text('Lyrics'), value: true, onChanged: (_) {});
    const note = Padding(padding: EdgeInsets.zero);
    const auto = SettingsWords(['Automatic backups'], SizedBox());
    final all = <Widget>[playback, gapless, lyrics, note, backup, auto];
    expect(searchSettings(all, '  '), all);
    expect(searchSettings(all, 'PAUSE'), [playback, gapless]);
    expect(searchSettings(all, 'playback'), [playback, gapless, lyrics]);
    expect(searchSettings(all, 'auto back'), [backup, auto]);
    expect(searchSettings(all, 'nothing'), isEmpty);
  });
}
