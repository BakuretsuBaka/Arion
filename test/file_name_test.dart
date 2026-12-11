import 'dart:convert';

import 'package:arion/services/downloads.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a long title is cut to fit a file name, between letters', () {
    final fitted = DownloadService.fitName('Ä' * 300);
    expect(utf8.encode(fitted).length, lessThanOrEqualTo(200));
    expect(fitted.runes.every((r) => r == 0xC4), isTrue);
    expect(DownloadService.fitName('Short'), 'Short');
  });
}
