import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the artist filled in on SoundCloud comes before the uploader', () {
    Map<String, dynamic> song(String id, [List<String>? artists]) =>
        {'id': id, 'title': 'T$id', 'webpage_url': 'https://soundcloud.com/a/$id', 'uploader': 'account', 'artists': ?artists};
    final (name, tracks) = SoundCloudSource(YtDlp()).listOf({
      'entries': [song('1', ['Given']), song('2'), song('3', [' '])],
    }, artist: true);
    expect([for (final t in tracks) t.artist], ['Given', 'account', 'account']);
    expect(name, 'account');
  });

  test('without a given artist the title names one', () {
    final (_, tracks) = SoundCloudSource(YtDlp()).listOf({
      'entries': [
        {'id': '1', 'title': 'Some Band - A Song', 'webpage_url': 'https://soundcloud.com/a/1', 'uploader': 'Unreleased', 'artists': ['unreleased']},
        {'id': '2', 'title': 'Some Band - A Song', 'webpage_url': 'https://soundcloud.com/a/2', 'uploader': 'Unreleased', 'artists': ['Given']},
        {'id': '3', 'title': 'given - A Song', 'webpage_url': 'https://soundcloud.com/a/3', 'uploader': 'Unreleased', 'artists': ['Given']},
      ],
    }, artist: false);
    expect([for (final t in tracks) (t.artist, t.title)], [('Some Band', 'A Song'), ('Given', 'Some Band - A Song'), ('Given', 'A Song')]);
  });
}
