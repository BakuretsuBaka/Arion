import 'dart:io';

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

  test('a value containing {1} is not filled in again', () {
    Lang.set('en', 'en');
    expect(tr('Saved “{0}” by {1}', ['My {1} mix', 'B']), 'Saved “My {1} mix” by B');
  });

  test('playlist counts', () {
    Lang.set('ru', 'en');
    expect([for (final n in [1, 3, 5]) playlistCountText(n)], ['1 плейлист', '3 плейлиста', '5 плейлистов']);
    Lang.set('en', 'en');
    expect(playlistCountText(1), '1 playlist');
  });

  test('plurals follow each language', () {
    Lang.set('ru', 'en');
    expect([for (final n in [1, 2, 5, 11, 21, 22, 25]) songCountText(n)],
        ['1 песня', '2 песни', '5 песен', '11 песен', '21 песня', '22 песни', '25 песен']);
    Lang.set('en', 'en');
    expect(songCountText(1), '1 song');
  });

  test('every tr() text is translated in every language', () {
    final keys = _trKeys().difference(_untranslated);
    expect(keys.length, greaterThan(300), reason: 'the source scan found too few tr() calls');
    for (final (name, table) in [('de', de), ('es', es), ('fr', fr), ('ru', ru)]) {
      expect(keys.where((k) => !table.containsKey(k)).toList()..sort(), isEmpty, reason: '$name is missing these');
    }
  });

  test('no translation is left over for text the app no longer shows', () {
    // Keys can also reach tr() through a variable, so any string in lib/ counts.
    final used = {..._literals(), ..._trKeys()}; // tr() texts can span joined literals
    for (final (name, table) in [('de', de), ('es', es), ('fr', fr), ('ru', ru)]) {
      expect(table.keys.where((k) => !used.contains(k)).toList()..sort(), isEmpty, reason: '$name has unused keys');
    }
  });
}

/// Every `tr('…')` text in lib/, read straight from the source.
Set<String> _trKeys() {
  // tr('…') or tr("…"), possibly over two lines; adjacent literals are joined.
  final call = RegExp(r'''\btr\(\s*((?:(?:'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*")\s*)+)[,)]''');
  final literal = RegExp(r''''((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)"''');
  final keys = <String>{};
  for (final f in _sources()) {
    for (final m in call.allMatches(f.readAsStringSync())) {
      final parts = literal.allMatches(m[1]!).map((l) => (l[1] ?? l[2])!);
      if (parts.any((p) => p.contains(r'$'))) continue; // built at runtime
      keys.add(parts.join().replaceAllMapped(RegExp(r"\\(.)"), (e) => _unescape(e[1]!)));
    }
  }
  // tr(on ? 'This' : 'That'): both can be shown.
  final either = RegExp(r'''\btr\(\s*[^'"(),;]*\?\s*'((?:[^'\\$]|\\.)*)'\s*:\s*'((?:[^'\\$]|\\.)*)'\s*[,)]''');
  for (final f in _sources()) {
    for (final m in either.allMatches(f.readAsStringSync())) {
      keys.addAll([m[1]!, m[2]!].map((k) => k.replaceAllMapped(RegExp(r"\\(.)"), (e) => _unescape(e[1]!))));
    }
  }
  return keys;
}

/// Shown as they are in every language.
const _untranslated = {'Arion', 'Hex', 'github.com/BakuretsuBaka/Arion', 'yt-dlp (YouTube Music, SoundCloud)'};

/// Every string literal in lib/ outside the translation tables. A small
/// scanner rather than a regex, so apostrophes in comments and quotes
/// inside `${…}` don't throw the pairing off.
Set<String> _literals() {
  final out = <String>{};
  for (final f in _sources()) {
    _scan(f.readAsStringSync(), 0, out, null);
  }
  return out;
}

/// Scans code from [i]; with [closeBrace] stops at the `}` that ends an
/// interpolation and returns the position after it.
int _scan(String src, int i, Set<String> out, String? closeBrace) {
  var depth = 0;
  while (i < src.length) {
    final c = src[i];
    if (src.startsWith('//', i)) {
      final nl = src.indexOf('\n', i);
      i = nl < 0 ? src.length : nl;
    } else if (src.startsWith('/*', i)) {
      final e = src.indexOf('*/', i + 2);
      i = e < 0 ? src.length : e + 2;
    } else if (c == "'" || c == '"') {
      final raw = i > 0 && src[i - 1] == 'r';
      final triple = src.startsWith(c * 3, i);
      final q = triple ? c * 3 : c;
      i += q.length;
      final text = StringBuffer();
      while (i < src.length && !src.startsWith(q, i)) {
        if (!raw && src[i] == '\\' && i + 1 < src.length) {
          text.write(_unescape(src[i + 1]));
          i += 2;
        } else if (!raw && src.startsWith(r'${', i)) {
          text.write('\u0000');
          i = _scan(src, i + 2, out, '}');
        } else {
          text.write(src[i++]);
        }
      }
      i += q.length;
      out.add(text.toString());
    } else if (closeBrace != null && c == '{') {
      depth++;
      i++;
    } else if (closeBrace != null && c == '}') {
      if (depth-- == 0) return i + 1;
      i++;
    } else {
      i++;
    }
  }
  return i;
}

/// lib/ without the translation tables themselves (tr.dart stays: it holds
/// texts such as "System default" that reach tr() through a variable).
Iterable<File> _sources() => Directory('lib').listSync(recursive: true).whereType<File>().where((f) =>
    f.path.endsWith('.dart') && !RegExp(r'[/\\]l10n[/\\](de|es|fr|ru)\.dart$').hasMatch(f.path));

String _unescape(String c) => switch (c) {
      'n' => '\n',
      't' => '\t',
      _ => c,
    };
