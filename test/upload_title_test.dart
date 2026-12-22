import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an upload’s title is split at the dash, without notes about the video', () {
    const split = YouTubeMusicSource.splitUploadTitle;
    expect(split('Some Band - A Song (Lyrics)'), ('Some Band', 'A Song'));
    expect(split('Some Band – A Song [Official Music Video] (HD)'), ('Some Band', 'A Song'));
    expect(split('Some Band - A Song (Lyric Video)'), ('Some Band', 'A Song'));
    expect(split('Some Band - A Song (feat. Guest) (Remix)'), ('Some Band', 'A Song (feat. Guest) (Remix)'));
    expect(split('Some Band - A Song - Live'), ('Some Band', 'A Song - Live'));
    expect(split('Jay-Kay Anthem (Lyrics)'), isNull);
    expect(split('Some Band - (Lyrics)'), isNull);
  });
}
