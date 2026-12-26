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

  test('words under a title are found, also above a row of choices', () {
    final waveform = ListTile(
      title: const Text('Waveform seek bar'),
      subtitle: Column(children: [
        const Text('Shows how loud each part is'),
        const SizedBox(height: 8),
        SegmentedButton<int>(segments: const [ButtonSegment(value: 0, label: Text('Everywhere'))], selected: const {0}),
      ]),
    );
    expect(searchSettings([waveform], 'loud'), [waveform]);
    expect(searchSettings([waveform], 'everywhere'), [waveform]);
  });
}
