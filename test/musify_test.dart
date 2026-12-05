import 'package:arion/sources/musify.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses the player stream-url response', () {
    const body = '{"url":"https://39s.musify.club/get/69/2558402/28554976/1/believer-unite.mp3?expires=1796482094&amp;sig=abc",'
        '"title":"Believer - Unite","cover":"https://41s.musify.club/img/70/839987/40552190.jpg","trackUrl":"/track/believer-unite-463644"}';
    expect(MusifySource.parseStreamUrl(body),
        'https://39s.musify.club/get/69/2558402/28554976/1/believer-unite.mp3?expires=1796482094&sig=abc');
  });

  test('missing url gives null', () {
    expect(MusifySource.parseStreamUrl('{"error":"nope"}'), isNull);
  });
}
