@Tags(['live'])
library;

import 'package:arion/sources/saavn.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('YouTube Music song by video id', () async {
    final t = await YouTubeMusicSource().song('dQw4w9WgXcQ');
    expect(t, isNotNull);
    expect(t!.title.toLowerCase(), contains('never gonna'));
    expect(t.duration, isNotNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('Saavn song by token', () async {
    final t = await SaavnSource().song('EToxUyFpcwQ');
    expect(t, isNotNull);
    expect(t!.title, 'Tum Hi Ho');
  }, timeout: const Timeout(Duration(seconds: 30)));
}
