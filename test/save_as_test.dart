import 'dart:io';

import 'package:arion/services/save_as.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Only says where to save, as the computers' dialogs do with this package.
class _Picker extends FileSelectorPlatform {
  _Picker(this.chosen);
  final String? chosen;

  @override
  Future<FileSaveLocation?> getSaveLocation({List<XTypeGroup>? acceptedTypeGroups, SaveDialogOptions options = const SaveDialogOptions()}) async =>
      chosen == null ? null : FileSaveLocation(chosen!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the file is copied to the chosen place', () async {
    final dir = await Directory.systemTemp.createTemp('arion-save');
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/in.flac')..writeAsBytesSync(List.filled(100000, 7));
    FileSelectorPlatform.instance = _Picker('${dir.path}/out put.flac');
    expect(await saveFileAs(source.path, name: 'out put.flac', android: false), isTrue);
    expect(File('${dir.path}/out put.flac').readAsBytesSync(), source.readAsBytesSync());
    FileSelectorPlatform.instance = _Picker(null);
    expect(await saveFileAs(source.path, name: 'x', android: false), isFalse);
  });

  test('a copy that fails leaves the file you meant to replace, and nothing half done', () async {
    final dir = await Directory.systemTemp.createTemp('arion-save');
    addTearDown(() => dir.delete(recursive: true));
    final old = File('${dir.path}/mine.flac')..writeAsStringSync('precious');
    for (final chosen in [old.path, '${dir.path}/new.flac']) {
      FileSelectorPlatform.instance = _Picker(chosen);
      await expectLater(saveFileAs('${dir.path}/missing', name: 'x', android: false), throwsA(isA<FileSystemException>()));
    }
    expect(old.readAsStringSync(), 'precious');
    expect([for (final f in dir.listSync()) f.path], [old.path]);
    // A copy that works does replace it, also with itself.
    FileSelectorPlatform.instance = _Picker(old.path);
    expect(await saveFileAs(old.path, name: 'x', android: false), isTrue);
    expect(old.readAsStringSync(), 'precious');
    final other = File('${dir.path}/other')..writeAsStringSync('new');
    await saveFileAs(other.path, name: 'x', android: false);
    expect(old.readAsStringSync(), 'new');
  });

  test('Android is given the path to copy from', () async {
    const channel = MethodChannel('arion/save');
    Object? asked;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked = call.arguments;
      return true;
    });
    expect(await saveFileAs('/tmp/a.flac', name: 'a.flac', android: true), isTrue);
    expect(asked, {'path': '/tmp/a.flac', 'name': 'a.flac'});
  });
}
