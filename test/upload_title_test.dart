import 'package:arion/core/upload_title.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an upload’s title is split at the dash, without notes about the video', () {
    const split = UploadTitle.split;
    expect(split('Some Band - A Song (Lyrics)'), ('Some Band', 'A Song'));
    expect(split('Some Band – A Song [Official Music Video] (HD)'), ('Some Band', 'A Song'));
    expect(split('Some Band - A Song (Lyric Video)'), ('Some Band', 'A Song'));
    expect(split('Some Band - A Song (feat. Guest) (Remix)'), ('Some Band', 'A Song (feat. Guest) (Remix)'));
    expect(split('Some Band - A Song - Take Two'), ('Some Band', 'A Song - Take Two'));
    expect(split('Jay-Kay Anthem (Lyrics)'), isNull);
    expect(split('Some Band - (Lyrics)'), isNull);
    expect(split('A Song - Remastered 2011'), isNull);
    UploadTitle.enabled = false;
    addTearDown(() => UploadTitle.enabled = true);
    expect(split('Some Band - A Song'), isNull);
  });
}
