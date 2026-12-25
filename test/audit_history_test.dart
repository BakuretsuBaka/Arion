import 'dart:io';

import 'package:arion/services/podcast_library.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

Directory tmp() => Directory.systemTemp.createTempSync('arion_history');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('followed artists follow to your other device, and leave it', () async {
    final a = await UserLibrary.load(directory: tmp()), b = await UserLibrary.load(directory: tmp());
    String? same(String id) => id;
    Future<void> send() async {
      final before = b.syncState(same, {});
      await b.applySync(before, a.syncState(same, {}), local: same, out: same, find: (_) => null, picture: (_) async => null);
    }

    a.follow('Juniper Vale');
    await send();
    expect(b.isFollowing('juniper vale'), isTrue);
    a.unfollow('Juniper Vale');
    await send();
    expect(b.followedArtists, isEmpty);
    await a.flush();
    await b.flush();
  });

  test('a backup brings podcasts back without undoing what is here', () async {
    final library = await PodcastLibrary.load(tmp());
    library.restore({
      'heard:podcast:made-up': true,
      'pos:podcast:other': {'ms': 5000, 'track': {'id': 'nonsense'}},
      'bad': 1,
    });
    expect(library.syncState()['heard:podcast:made-up'], true);
    library.restore({'pos:podcast:other': {'ms': 9000}});
    expect((library.syncState()['pos:podcast:other'] as Map)['ms'], 5000);
    await library.flush();
  });

  test('a remembered link goes when another file takes the path', () async {
    final dir = tmp();
    final file = File('${dir.path}/a.mp3')..writeAsStringSync('first recording');
    final user = await UserLibrary.load(directory: dir);
    final id = 'local:${file.path}';
    user.noteOwnLink(id, 'https://x.invalid/first');
    expect(user.ownLink(id), 'https://x.invalid/first');
    // Tags written by Arion: still the same song.
    final edited = user.aboutToEdit(file.path);
    file.writeAsStringSync('first recording, now with tags');
    edited();
    expect(user.ownLink(id), 'https://x.invalid/first');
    file.writeAsStringSync('another');
    expect(user.ownLink(id), isNull);
    user.noteOwnLink(id, 'https://x.invalid/second');
    expect(user.ownLink(id), 'https://x.invalid/second');
    await user.flush();
  });
}
