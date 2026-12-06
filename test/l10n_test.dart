import 'package:arion/l10n/de.dart';
import 'package:arion/l10n/es.dart';
import 'package:arion/l10n/fr.dart';
import 'package:arion/l10n/ru.dart';
import 'package:arion/l10n/tr.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every translation keeps the same {0} {1} placeholders', () {
    final ph = RegExp(r'\{\d\}');
    for (final (name, table) in [('de', de), ('es', es), ('fr', fr), ('ru', ru)]) {
      for (final e in table.entries) {
        expect(ph.allMatches(e.value).map((m) => m[0]).toSet(), ph.allMatches(e.key).map((m) => m[0]).toSet(),
            reason: '$name: ${e.key}');
      }
    }
  });

  test('tr falls back to English and fills in values', () {
    Lang.set('en', 'en');
    expect(tr('Settings'), 'Settings');
    Lang.set('de', 'en');
    expect(tr('Settings'), 'Einstellungen');
    expect(tr('Saved “{0}” by {1}', ['A', 'B']), '„A“ von B gespeichert');
    expect(tr('Not in the table'), 'Not in the table');
    Lang.set('system', 'fr');
    expect(Lang.code, 'fr');
    Lang.set('system', 'ja');
    expect(Lang.code, 'en');
  });

  test('plurals follow each language', () {
    Lang.set('ru', 'en');
    expect([for (final n in [1, 2, 5, 11, 21, 22, 25]) songCountText(n)],
        ['1 песня', '2 песни', '5 песен', '11 песен', '21 песня', '22 песни', '25 песен']);
    Lang.set('en', 'en');
    expect(songCountText(1), '1 song');
  });
}
