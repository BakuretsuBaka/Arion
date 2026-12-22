import 'package:arion/services/links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only a link on its own is opened when pasted', () {
    expect(pastedLink(' https://soundcloud.com/a/b\n'), 'https://soundcloud.com/a/b');
    expect(pastedLink('https://example.org/page'), 'https://example.org/page');
    for (final other in [null, '', 'a song name', 'see https://soundcloud.com/a/b', 'example.org', 'https://a.org/x https://b.org/y', 'file:///tmp/a.mp3', '12:30']) {
      expect(pastedLink(other), isNull, reason: '$other');
    }
  });
}
