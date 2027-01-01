import 'dart:io';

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

  test('a menu holds what stands under it', () {
    const a = SettingsHeader('A', id: 'a'), b = SettingsHeader('B', id: 'b');
    const one = ListTile(title: Text('One')), two = ListTile(title: Text('Two')), three = ListTile(title: Text('Three'));
    expect(settingsIn([a, one, two, b, three], 'a'), [one, two]);
    expect(settingsIn([a, one, two, b, three], 'b'), [three]);
    expect(settingsIn([a, one], 'c'), isEmpty);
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

  test('a setting that is found brings its sub-settings with it', () {
    const playback = SettingsHeader('Playback'), privacy = SettingsHeader('Privacy');
    const lyrics = ListTile(title: Text('Lyrics'), subtitle: Text('Synced words'));
    const other = ListTile(title: Text('Gapless'));
    const files = SubSetting(['Lyrics'], ListTile(title: Text('Files beside downloads')));
    const slider = SubSetting(['Lyrics'], SettingsWords(['Offset'], SizedBox()));
    const extras = SubSetting(['Podcasts'], ListTile(title: Text('Chapters')));
    const podcasts = ListTile(title: Text('Podcasts'));
    final all = <Widget>[playback, lyrics, other, files, slider, podcasts, privacy, extras];
    // Right under it, also from further down or another section, each once.
    expect(searchSettings(all, 'synced'), [playback, lyrics, files, slider]);
    expect(searchSettings(all, 'podcasts'), [playback, podcasts, extras]);
    expect(searchSettings(all, 'playback'), [playback, lyrics, files, slider, other, podcasts, extras]);
    // Found by its own words, a sub-setting comes without the others.
    expect(searchSettings(all, 'beside'), [playback, files]);
    expect(searchSettings(all, 'chapters'), [privacy, extras]);
  });

  test('every sub-setting names a setting that is there', () {
    final page = File('lib/ui/settings_page.dart').readAsStringSync();
    final named = [
      for (final list in RegExp(r'SubSetting\(\[(.*?)\], ').allMatches(page))
        for (final name in RegExp(r"tr\('(.*?)'\)").allMatches(list[1]!)) name[1]!,
    ];
    expect(named.length, greaterThan(10));
    for (final name in named) {
      expect(page, contains("title: Text(tr('$name'))"));
    }
  });
}
