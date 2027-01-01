import 'dart:io';

import 'package:arion/services/media_session.dart';
import 'package:arion/services/square_cover.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('arion_system_cover'));
  tearDown(() => dir.deleteSync(recursive: true));

  Uri picture(String name, int width, int height, {bool png = false}) {
    final image = img.Image(width: width, height: height);
    return (File('${dir.path}/$name')..writeAsBytesSync(png ? img.encodePng(image) : img.encodeJpg(image))).uri;
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  test('only clearly uneven pictures are cut', () {
    for (final (w, h, uneven) in [(160, 90, true), (90, 160, true), (480, 360, true), (100, 100, false), (102, 100, false)]) {
      expect(notSquare(img.encodeJpg(img.Image(width: w, height: h))), uneven, reason: '$w x $h');
      expect(notSquare(img.encodePng(img.Image(width: w, height: h))), uneven, reason: '$w x $h');
    }
    expect(notSquare(img.encodeJpg(img.Image(width: 9, height: 9)).sublist(0, 5)), isFalse);
  });

  test('the system gets a square cut from a video’s frame, and a proper cover at once', () async {
    final covers = SquareCovers(dir);
    var changed = 0;
    Uri? of(Uri art) => covers.of(art, frame: true, fetch: null, changed: () => changed++);
    final square = picture('square', 100, 100);
    expect(of(square), square);
    final wide = picture('wide', 160, 90);
    expect(of(wide), isNull);
    expect(of(wide), isNull);
    await until(() => changed > 0);
    final cut = img.decodeImage(File.fromUri(of(wide)!).readAsBytesSync())!;
    expect((cut.width, cut.height), (90, 90));
    expect(changed, 1);
    // One that can't be read is left to the system.
    final odd = (File('${dir.path}/odd')..writeAsStringSync('no picture')).uri;
    expect(of(odd), odd);
    final gone = File('${dir.path}/gone').uri;
    expect(of(gone), gone);
  });

  test('a frame that is still online is fetched first, other covers are not held up', () async {
    final covers = SquareCovers(dir);
    final asked = <String>[];
    var changed = 0;
    Uri? of(String url, {required bool frame}) =>
        covers.of(Uri.parse(url), frame: frame, fetch: (url) async => asked.add(url), changed: () => changed++);
    expect(of('https://example.com/cover.jpg', frame: false), Uri.parse('https://example.com/cover.jpg'));
    expect(asked, isEmpty);
    expect(of('https://i.ytimg.com/vi/x/hq720.jpg', frame: true), isNull);
    expect(of('https://i.ytimg.com/vi/x/hq720.jpg', frame: true), isNull);
    await until(() => changed == 1);
    expect(asked, ['https://i.ytimg.com/vi/x/hq720.jpg']);
    // Couldn't be saved: better the whole frame than none.
    expect(of('https://i.ytimg.com/vi/x/hq720.jpg', frame: true), Uri.parse('https://i.ytimg.com/vi/x/hq720.jpg'));
  });
}
