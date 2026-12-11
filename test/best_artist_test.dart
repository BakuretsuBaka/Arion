import 'package:arion/sources/source.dart';
import 'package:arion/ui/widgets/track_actions.dart';
import 'package:flutter_test/flutter_test.dart';

OnlineResult artist(String title, [String? art]) =>
    OnlineResult(title: title, subtitle: 'Artist', kind: ResultKind.artist, artUrl: art);

void main() {
  test('the same spelling wins over an empty near-copy listed first', () {
    final real = artist('SosMula', 'https://example.com/a.jpg');
    final hits = [artist('Sos Mula'), real, artist('Kim Dracula & SosMula')];
    expect(bestArtist(hits, 'SosMula'), same(real));
  });

  test('else a match ignoring spaces, with a picture first', () {
    final pictured = artist('Sos Mula', 'https://example.com/a.jpg');
    expect(bestArtist([artist('Sos-Mula'), pictured], 'SosMula'), same(pictured));
    expect(bestArtist([artist('Someone else')], 'SosMula'), isNull);
  });
}
