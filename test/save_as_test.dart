import 'dart:io';

import 'package:arion/services/save_as.dart';
import 'package:file_picker/file_picker.dart';
// The picker's own seam for tests.
// ignore: depend_on_referenced_packages
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Writes what it is given to the chosen place, as the computers' pickers do.
class _Picker extends FilePickerPlatform {
  _Picker(this.chosen);
  final String? chosen;
  int? given;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    given = bytes.length;
    if (chosen == null) return null;
    File(chosen!).writeAsBytesSync(bytes);
    return Uri.file(chosen!);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the file is copied to the chosen place, not handed over in memory', () async {
    final dir = await Directory.systemTemp.createTemp('arion-save');
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/in.flac')..writeAsBytesSync(List.filled(100000, 7));
    final picker = _Picker('${dir.path}/out put.flac');
    FilePickerPlatform.instance = picker;
    expect(await saveFileAs(source.path, name: 'out put.flac', title: 'Save', android: false), isTrue);
    expect(picker.given, 0);
    expect(File('${dir.path}/out put.flac').readAsBytesSync(), source.readAsBytesSync());
    FilePickerPlatform.instance = _Picker(null);
    expect(await saveFileAs(source.path, name: 'x', title: 'Save', android: false), isFalse);
    // A copy that fails leaves nothing at the chosen place.
    FilePickerPlatform.instance = _Picker('${dir.path}/half.flac');
    await expectLater(saveFileAs('${dir.path}/missing', name: 'x', title: 'Save', android: false), throwsA(isA<FileSystemException>()));
    expect(File('${dir.path}/half.flac').existsSync(), isFalse);
  });

  test('Android is given the path to copy from', () async {
    const channel = MethodChannel('arion/save');
    Object? asked;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      asked = call.arguments;
      return true;
    });
    expect(await saveFileAs('/tmp/a.flac', name: 'a.flac', title: 'Save', android: true), isTrue);
    expect(asked, {'path': '/tmp/a.flac', 'name': 'a.flac'});
  });
}
