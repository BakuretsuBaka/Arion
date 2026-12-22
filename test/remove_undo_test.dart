import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('removed songs come back where they were, once', () async {
    final dir = await Directory.systemTemp.createTemp('arion_undo');
    final user = await UserLibrary.load(directory: dir);
    addTearDown(() async {
      await user.flush();
      user.dispose();
      await dir.delete(recursive: true);
    });
    Track song(String id) => Track(id: 'saavn:$id', title: id, artist: 'Band', origin: TrackOrigin.saavn);
    final list = user.createPlaylist('Road trip', tracks: [for (final id in ['a', 'b', 'c', 'd']) song(id)]);
    final added = Map.of(list.added);

    user.removeFromPlaylistUndoably(list, ['saavn:d', 'saavn:b']);
    expect(list.trackIds, ['saavn:a', 'saavn:c']);
    expect(user.undoRemoval(), isTrue);
    expect(list.trackIds, ['saavn:a', 'saavn:b', 'saavn:c', 'saavn:d']);
    expect(list.added, added);
    expect(user.stored('saavn:b')?.title, 'b');
    expect(user.undoRemoval(), isFalse);
  });
}
