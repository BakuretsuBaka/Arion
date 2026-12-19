import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:arion/services/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('version comparison', () {
    expect(UpdateService.isNewer('v1.0.1', '1.0.0'), isTrue);
    expect(UpdateService.isNewer('v1.2.10', '1.2.9'), isTrue);
    expect(UpdateService.isNewer('1.0.0', '1.0.0'), isFalse);
    expect(UpdateService.isNewer('v0.9.9', '1.0.0'), isFalse);
    expect(UpdateService.isNewer('v2.0', '1.9.9+5'), isTrue);
  });

  test('release notes lose markdown', () {
    expect(UpdateService.plainNotes('## What\'s new\n**Full Changelog**: [compare](https://x)'), "What's new\nFull Changelog: compare");
  });

  test('Android gets the APK for its chip, universal as fallback', () {
    expect(UpdateService.androidAbiAsset(Abi.androidArm64), 'Arion-android-arm64-v8a.apk');
    expect(UpdateService.androidAbiAsset(Abi.androidArm), 'Arion-android-armeabi-v7a.apk');
    expect(UpdateService.androidAbiAsset(Abi.androidX64), 'Arion-android-x86_64.apk');
    expect(UpdateService.androidAbiAsset(Abi.macosArm64), isNull);
    final assets = [
      {'name': 'Arion-android-universal.apk'},
      {'name': 'Arion-android-arm64-v8a.apk'},
    ];
    final want = ['Arion-android-arm64-v8a.apk', 'Arion-android-universal.apk'];
    expect(UpdateService.pickAsset(assets, want)?['name'], 'Arion-android-arm64-v8a.apk');
    expect(UpdateService.pickAsset(assets.sublist(0, 1), want)?['name'], 'Arion-android-universal.apk');
    expect(UpdateService.pickAsset(const [], want), isNull);
  });

  test('only a folder of Arion’s own files is replaced by an update', () {
    final dir = Directory.systemTemp.createTempSync('arion-own');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/arion').writeAsStringSync('x');
    Directory('${dir.path}/lib').createSync();
    Directory('${dir.path}/data').createSync();
    File('${dir.path}/arion.png').writeAsStringSync('x');
    expect(UpdateService.isOwnFolder(dir.path, 'arion'), isTrue);
    // Someone else's file in it: never swapped out.
    File('${dir.path}/notes.txt').writeAsStringSync('keep me');
    expect(UpdateService.isOwnFolder(dir.path, 'arion'), isFalse);
    File('${dir.path}/notes.txt').deleteSync();
    expect(UpdateService.isOwnFolder(dir.path, 'arion'), isTrue);
    Directory('${dir.path}/data').deleteSync();
    expect(UpdateService.isOwnFolder(dir.path, 'arion'), isFalse);
    expect(UpdateService.isOwnFolder('${dir.path}/missing', 'arion'), isFalse);
  });
}
