import 'dart:io';
import 'package:arion/core/play_context.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a recently played album of your files arrives with the other device’s own copies', () async {
    final dirs = [await Directory.systemTemp.createTemp('arion-a'), await Directory.systemTemp.createTemp('arion-b')];
    addTearDown(() async {
      for (final d in dirs) {
        await d.delete(recursive: true);
      }
    });
    final a = await UserLibrary.load(directory: dirs[0]), b = await UserLibrary.load(directory: dirs[1]);
    Track file(String folder) => Track(id: 'local:/$folder/one.mp3', title: 'One', artist: 'Paper Ferries', album: 'Crossing', origin: TrackOrigin.local, path: '/$folder/one.mp3', uri: '/$folder/one.mp3');
    final here = file('a'), there = file('b');
    a.addRecentContext(PlayContext.collection(title: 'Crossing', subtitle: 'Paper Ferries', isAlbum: true, tracks: [here]), [here]);

    String? out(String id) => id == here.id || id == there.id ? 'file:one' : null;
    final sent = a.syncState(out, const {});
    expect(sent.toString(), isNot(contains('/a/one.mp3')), reason: 'a place on this device stays here');

    await b.applySync(
      b.syncState(out, const {}),
      sent,
      local: (id) => id == 'file:one' ? there.id : null,
      out: out,
      find: (id) => id == there.id ? there : null,
      picture: (_) async => null,
    );
    expect(b.recent.single.context!.trackIds, [there.id]);
    await a.flushed();
    await b.flushed();
  });
}
