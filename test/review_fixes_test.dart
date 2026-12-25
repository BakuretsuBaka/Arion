import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/song_match.dart';
import 'package:arion/services/sync_merge.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Directory tmp() => Directory.systemTemp.createTempSync('arion_review');

Track song(String title, {String id = 'saavn:1'}) => Track(
    id: id, title: title, artist: 'Atlas', origin: TrackOrigin.saavn, uri: 'https://x.invalid/a', duration: const Duration(minutes: 3));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => tmp().path);

  test('another recording is not the same song', () {
    bool same(String a, String b) => sameNames(song(a), song(b, id: 'saavn:2'));
    for (final other in [
      'Harbor (Live from the Hall)',
      'Harbor (Instrumental Version)',
      'Harbor (Acoustic Version)',
      'Harbor (feat. Guest) [Remix]',
      'Harbor feat. Guest - Live',
    ]) {
      expect(same(other, 'Harbor'), isFalse, reason: other);
    }
    expect(same('Harbor (from "Alive")', 'Harbor'), isTrue);
    expect(same('Harbor (feat. Guest)', 'Harbor'), isTrue);
    expect(same('Harbor (Acoustic Version)', 'Harbor - Acoustic'), isTrue);
  });

  test('an undone edit stays undone after a backup restore', () async {
    final user = await UserLibrary.load(directory: tmp());
    const id = 'local:/made/up/a.mp3';
    user.editInApp(id, title: 'Mine', artist: 'Me', album: 'Own', genres: []);
    await user.importData(await user.exportData());
    user.undoAppEdit(id);
    expect(user.hasAppEdit(id), isFalse);
    await user.flush();
  });

  test('a removed album cover and an undone edit stay gone on both devices', () async {
    final a = await UserLibrary.load(directory: tmp()), b = await UserLibrary.load(directory: tmp());
    for (final u in [a, b]) {
      u.toggleLike(song('Harbor'));
    }
    String? same(String id) => id;
    final picture = Uint8List.fromList(List.filled(64, 7));
    SyncState state(UserLibrary u) => u.syncState(same, {for (final path in u.syncPictures) path: 'sha'});
    var base = state(a);
    Future<void> sync() async {
      final merged = merge3(base, state(a), state(b));
      for (final u in [a, b]) {
        await u.applySync(state(u), merged, local: same, out: same, find: (_) => null, picture: (_) async => picture);
      }
      base = merged;
    }

    await a.setAlbumCover(['saavn:1'], picture);
    a.editInApp('saavn:1', title: 'Mine', artist: 'Me', album: 'Own', genres: []);
    await sync();
    expect((b.syncPictures.isNotEmpty, b.hasAppEdit('saavn:1')), (true, true));
    a.removeAlbumCover(['saavn:1']);
    a.undoAppEdit('saavn:1');
    await sync();
    await sync();
    for (final u in [a, b]) {
      expect((u.syncPictures.isNotEmpty, u.hasAppEdit('saavn:1')), (false, false));
      await u.flush();
    }
  });
}
