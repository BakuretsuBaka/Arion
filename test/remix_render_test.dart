import 'package:arion/core/remix.dart';
import 'package:arion/services/remix_render.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fades are placed in the original’s time, inside the trim', () {
    const fx = RemixFx(speed: 1.25, preservePitch: false, trimStart: Duration(seconds: 2), fadeIn: Duration(seconds: 2), fadeOut: Duration(seconds: 2));
    final options = renderOptions(fx, 'out.flac', length: const Duration(seconds: 12));
    expect(options['start'], '2.000');
    expect(options.containsKey('end'), isFalse);
    expect(options['speed'], '1.25');
    expect(options['audio-pitch-correction'], 'no');
    expect(options['af'], contains('lavfi=[afade=t=in:st=2.000:d=2.500,afade=t=out:st=9.500:d=2.500]'));
    final plain = renderOptions(const RemixFx(speed: 1.1, trimEnd: Duration(seconds: 30)), 'out.flac');
    expect(plain['end'], '30.000');
    expect(plain.containsKey('af'), isFalse);
  });
}
