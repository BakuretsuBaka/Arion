import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Ink paints on the nearest Material, which is often the page behind: Genres
/// tiles once stayed visible over other tabs that way. Use a DecoratedBox with
/// a transparent Material inside, as BrowseCategories does. An Ink that sits
/// directly on its own tile's Material is fine, and is listed here.
void main() {
  const allowed = {'lib/ui/tabs/genres_tab.dart': 1};

  test('no Ink is added without being checked', () {
    final ink = RegExp(r'\bInk(\.image)?\(');
    final found = <String, int>{};
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final n = ink.allMatches(file.readAsStringSync()).length;
      if (n > 0) found[file.path.replaceAll(r'\', '/')] = n;
    }
    expect(found, allowed, reason: 'see the note at the top of this test');
  });
}
