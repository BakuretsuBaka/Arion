import 'package:arion/sources/site_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a title from another site names the artist unless the site does', () {
    (String, String) names(Map<String, dynamic> info, {bool searched = false}) {
      final t = SiteLink.fromInfo({'id': '1', 'webpage_url': 'https://vimeo.com/1', ...info}, 'https://vimeo.com/1', searched: searched);
      return (t.artist, t.title);
    }

    const upload = 'Some Band - A Song (Lyrics)';
    expect(names({'title': upload, 'uploader': 'someone'}), ('Some Band', 'A Song'));
    expect(names({'title': upload, 'uploader': 'someone', 'artist': 'Given'}), ('Given', 'Some Band - A Song'));
    expect(names({'title': 'ignored', 'track': 'A - B', 'uploader': 'someone'}), ('someone', 'A - B'));
    expect(names({'title': 'A Song', 'uploader': 'someone'}), ('someone', 'A Song'));
    expect(names({'title': 'A Page - A Site'}, searched: true), ('Unknown artist', 'A Page - A Site'));
  });
}
