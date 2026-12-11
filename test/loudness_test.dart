import 'dart:io';

import 'package:arion/services/loudness.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  test('reads the measuring filter’s summary', () {
    expect(LoudnessService.parse('Summary:\n  I:  -7.5 LUFS\n  Peak:  0.9 dBFS\n'), (lufs: -7.5, peak: 0.9));
    expect(LoudnessService.parse('I: -70.0 LUFS\nPeak: -inf dBFS'), isNull);
    expect(LoudnessService.parse('I: -12.0 LUFS'), isNull);
  });

  test('loud songs go down, quiet ones up only as far as their peaks allow', () {
    expect(LoudnessService.decibels((lufs: -7.5, peak: 0.9)), -6.5);
    expect(LoudnessService.decibels((lufs: -20, peak: -10)), 6);
    expect(LoudnessService.decibels((lufs: -20, peak: -2)), 2);
    expect(LoudnessService.decibels((lufs: -20, peak: 0.5)), 0);
    expect(LoudnessService.decibels(null), -5);
  });

  test('a song is measured once and remembered', () async {
    final dir = Directory.systemTemp.createTempSync('arion_loud');
    var asked = 0;
    final service = LoudnessService(dir, meter: (_) async {
      asked++;
      return (lufs: -9.0, peak: -1.0);
    });
    final media = Media('/song.mp3');
    await Future.wait([service.measure('a', media), service.measure('a', media)]);
    await service.measure('a', media);
    expect(asked, 1);
    service.save();
    expect(LoudnessService(dir).of('a'), (lufs: -9.0, peak: -1.0));
  });
}
