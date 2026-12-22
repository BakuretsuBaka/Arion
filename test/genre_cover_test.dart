import 'dart:io';
import 'dart:typed_data';

import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a genre picture is replaced under a new name, and can be removed', () async {
    final folder = Directory.systemTemp.createTempSync('arion_genre');
    addTearDown(() => folder.deleteSync(recursive: true));
    final user = await UserLibrary.load(directory: folder);
    final key = genreCoverKey('Rock');
    expect(genreCoverKey('rock'), key);

    await user.setCover(key, Uint8List.fromList([1]));
    final first = user.coverPath(key)!;
    await user.setCover(key, Uint8List.fromList([2]));
    final second = user.coverPath(key)!;
    expect(second, isNot(first));
    expect(File(first).existsSync(), isFalse);
    expect(File(second).readAsBytesSync(), [2]);

    user.removeCover(key);
    expect(user.coverPath(key), isNull);
    expect(File(second).existsSync(), isFalse);
    await user.flush();
  });
}
