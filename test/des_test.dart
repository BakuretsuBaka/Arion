import 'dart:convert';

import 'package:arion/core/des.dart';
import 'package:arion/sources/saavn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('decrypts a real JioSaavn media url', () {
    const enc = 'ID2ieOjCrwfgWvL5sXl4B1ImC5QfbsDy3oAkJDMbq8VkXOZU65DcFdrDhsTWIRT7u/8vMld9DHecVMFCBmD5/Rw7tS9a8Gtq';
    expect(
      SaavnSource.decryptMediaUrl(enc),
      'https://aac.saavncdn.com/248/46944eb7b4b31f5b0abf5eb2e1be2d2a_96.mp4',
    );
  });

  test('round trips', () {
    final des = Des(utf8.encode('38346591'));
    final data = utf8.encode('hello arion, this is a test');
    expect(utf8.decode(des.decryptEcb(des.encryptEcb(data))), 'hello arion, this is a test');
  });
}
