import 'dart:convert';

import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/soundcloud_web.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoYtDlp implements YtDlp {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  const key = 'abcdefghijklmnopqrstuvwxyz012345';
  Map<String, Object?> song(int id, {String? title, String? policy}) => {
        'id': id,
        if (title != null) ...{'title': title, 'permalink_url': 'https://soundcloud.com/ferries/$id', 'full_duration': 60000, 'policy': policy, 'user': {'username': 'Ferries'}},
      };

  test('the key is read from the site, and again when it stops working', () async {
    var keys = 0;
    final web = SoundCloudWeb(get: (uri) async {
      if (uri.host == 'soundcloud.com') return '<script src="https://a-v2.sndcdn.com/assets/app.js"></script>';
      if (uri.host == 'a-v2.sndcdn.com') return 'client_id:"${(++keys == 1 ? 'x' * 32 : key)}"';
      if (uri.queryParameters['client_id'] != key) throw Exception('401');
      return '{"ok":true}';
    });
    expect(await web.get('/x'), {'ok': true});
    expect(keys, 2);
  });

  test('a set’s songs are filled in, in order, without previews', () async {
    final source = SoundCloudSource(_NoYtDlp(), web: SoundCloudWeb(get: (uri) async {
      if (uri.host == 'soundcloud.com') return '<script src="https://a-v2.sndcdn.com/assets/app.js"></script>';
      if (uri.host == 'a-v2.sndcdn.com') return 'client_id:"$key"';
      if (uri.path == '/tracks') return jsonEncode([song(3, title: 'Three'), song(2, title: 'Two', policy: 'SNIP')]);
      return jsonEncode({'tracks': [song(1, title: 'One'), song(2), song(3)]});
    }));
    final songs = await source.expand(OnlineResult(title: 's', subtitle: '', kind: ResultKind.collection, collectionId: 'https://soundcloud.com/ferries/sets/s'));
    expect(songs.map((t) => (t.id, t.title, t.artist)), [('sc:1', 'One', 'Ferries'), ('sc:3', 'Three', 'Ferries')]);
  });

  test('a profile’s shop is told apart from its links', () {
    final (merch, links) = SoundCloudSource.profilesOf([
      {'url': 'https://ferries.example', 'title': '', 'network': 'personal'},
      {'url': 'https://store.ferries.example/', 'title': '', 'network': 'personal'},
      {'url': 'https://instagram.com/ferries', 'network': 'instagram'},
      {'url': 'javascript:alert(1)', 'network': 'personal'},
    ]);
    expect(merch, 'https://store.ferries.example/');
    expect(links.map((l) => l.label), ['Website', 'Instagram']);
  });
}
