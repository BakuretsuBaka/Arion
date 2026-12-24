import 'dart:math';
import 'dart:typed_data';

import 'package:arion/services/sealed.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final key = sealKey('pair key', 'answer\n1\n2');
  Uint8List data(int length) => Uint8List.fromList(List.generate(length, (i) => i * 31 % 251));

  test('what is sealed opens again, however it arrives in pieces', () async {
    for (final length in [0, 1, 65535, 65536, 65537, 200000]) {
      final sealed = await sealBytes(key, data(length));
      expect(await unsealBytes(key, sealed), data(length), reason: '$length');
      final random = Random(length);
      Stream<List<int>> pieces() async* {
        for (var at = 0; at < sealed.length;) {
          final next = min(sealed.length, at + 1 + random.nextInt(9000));
          yield sealed.sublist(at, next);
          at = next;
        }
      }

      final opened = await unseal(key, pieces()).expand((b) => b).toList();
      expect(opened, data(length), reason: '$length in pieces');
    }
  });

  test('anything changed, cut off, added or sealed for something else is refused', () async {
    final sealed = await sealBytes(key, data(150000));
    Future<void> refused(List<int> bytes, [List<int>? with_]) =>
        expectLater(unsealBytes(with_ ?? key, bytes), throwsA(isA<SealedException>()));
    for (final at in [0, 3, 4, 100, sealed.length - 1]) {
      await refused(Uint8List.fromList(sealed)..[at] ^= 1);
    }
    const frame = 4 + 65536 + 16;
    await refused(sealed.sublist(0, frame)); // cut between frames
    await refused(sealed.sublist(0, sealed.length - 1));
    await refused([...sealed, 0]);
    await refused([...sealed.sublist(frame, 2 * frame), ...sealed.sublist(0, frame), ...sealed.sublist(2 * frame)]);
    await refused(sealed, sealKey('pair key', 'answer\n1\n3'));
    await refused(sealed, sealKey('another key', 'answer\n1\n2'));
    await refused(const []);
  });
}
