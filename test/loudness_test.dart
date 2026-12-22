import 'dart:io';

import 'package:arion/services/loudness.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  test('reads the measuring filter’s summary', () {
    final read = LoudnessService.parse('{"lavfi.r128.M":"-9.1","lavfi.r128.I":"-7.500","lavfi.r128.sample_peak":"0.500"}')!;
    expect(read.lufs, -7.5);
    expect(read.peak, closeTo(-6.02, 0.01));
    expect(LoudnessService.parse('{"lavfi.r128.I":"-70.000","lavfi.r128.sample_peak":"0.000"}'), isNull);
    expect(LoudnessService.parse('{"lavfi.r128.I":"-12.000"}'), isNull);
    // Nothing from the filter: the property is empty.
    expect(LoudnessService.parse(''), isNull);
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
