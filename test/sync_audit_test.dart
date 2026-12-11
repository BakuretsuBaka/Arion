import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/sync_merge.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' hide Track;

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async => playingController.add(false);
  @override
  Future<void> open(Playable playable, {bool play = true}) async => playingController.add(play);
}

Track song(String n) => Track(id: 'saavn:$n', title: n, artist: 'x', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the queue a device hands over is plain data', () async {
    final dir = await Directory.systemTemp.createTemp('arion_session');
    final user = await UserLibrary.load(directory: dir);
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    addTearDown(() async {
      player.dispose();
      user.dispose();
      await dir.delete(recursive: true);
    });
    await player.playQueue([song('a'), song('b'), song('c')], start: 0);
    final snapshot = player.sessionSnapshot()!;
    expect((snapshot['order'] as List).every((t) => t is Map), isTrue);
    expect(jsonDecode(jsonEncode(snapshot))['order'], hasLength(3));
  });

  test('missing songs go back where they were, in any size of list', () {
    String file(int n) => 'file:${n.toRadixString(16).padLeft(64, '0')}';
    final ids = [for (var n = 0; n < 3; n++) file(n)];
    // Songs 1 and 2 are files this device doesn't have.
    final base = <String, Object?>{'order:x': ['saavn:a', ids[1], ids[2], 'saavn:b', ids[0]]};
    final now = <String, Object?>{'order:x': ['saavn:b', 'saavn:a', ids[0]]};
    final kept = keepMissing(now, base, {ids[0]}, {ids[0]});
    expect(kept['order:x'], ['saavn:b', 'saavn:a', ids[1], ids[2], ids[0]]);

    // Ten thousand online songs, nothing missing: nothing to put back.
    final big = [for (var i = 0; i < 10000; i++) 'saavn:$i'];
    final watch = Stopwatch()..start();
    expect(keepMissing({'order:y': big}, {'order:y': big}, {}, {})['order:y'], big);
    expect(watch.elapsedMilliseconds, lessThan(200));
  });

  test('a rename on one device and a pin on the other both stay', () {
    final base = {'pl:1': {'name': 'Old', 'pinned': false}};
    final renamed = {'pl:1': {'name': 'New', 'pinned': false}};
    final pinned = {'pl:1': {'name': 'Old', 'pinned': true}};
    expect(merge3(base, renamed, pinned)['pl:1'], {'name': 'New', 'pinned': true});
    expect(merge3(base, pinned, renamed)['pl:1'], {'name': 'New', 'pinned': true});
    // Both renamed: this side's name.
    expect(merge3(base, renamed, {'pl:1': {'name': 'Other', 'pinned': false}})['pl:1'], {'name': 'New', 'pinned': false});
  });
}
