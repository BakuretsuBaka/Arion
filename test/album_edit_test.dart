import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a cover chosen for an album goes before each song’s own until removed', () async {
    final folder = await Directory.systemTemp.createTemp('arion-album-cover');
    addTearDown(() => folder.delete(recursive: true));
    final user = await UserLibrary.load(directory: folder);
    final one = Track(id: 'a', title: 'One', artist: 'Band', origin: TrackOrigin.youtube, uri: 'a');
    await user.setCover('a', Uint8List.fromList([1]));
    final own = user.resolve(one).artPath;
    await user.setAlbumCover(['a', 'b'], Uint8List.fromList([2]));
    final chosen = user.albumCoverPath('a')!;
    expect(user.resolve(one).artPath, chosen);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect((await UserLibrary.load(directory: folder)).albumCoverPath('b'), chosen);
    user.removeAlbumCover(['a']);
    expect(File(chosen).existsSync(), isTrue, reason: 'b still has it');
    user.removeAlbumCover(['b']);
    expect(File(chosen).existsSync(), isFalse);
    expect(user.resolve(one).artPath, own);
    await Future<void>.delayed(const Duration(milliseconds: 600));
  });
}
