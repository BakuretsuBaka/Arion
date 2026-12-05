import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('strips download-site watermarks', () {
    expect(cleanTag('Zillakami [mp3xa.cc]'), 'Zillakami');
    expect(cleanTag('Song (www.MusicSite.net)'), 'Song');
    expect(cleanTag('Album - mp3xa.cc'), 'Album');
    expect(cleanTag('mp3xa.cc - Song'), 'Song');
  });
  test('leaves normal names alone', () {
    expect(cleanTag('Song (Remastered 2011)'), 'Song (Remastered 2011)');
    expect(cleanTag('Will.i.am'), 'Will.i.am');
    expect(cleanTag('Panic! at the Disco'), 'Panic! at the Disco');
    expect(cleanTag('Song [Live]'), 'Song [Live]');
    expect(cleanTag('Mr. Brightside'), 'Mr. Brightside');
  });
}
