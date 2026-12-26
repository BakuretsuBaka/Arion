import 'dart:math';

import 'package:arion/core/play_queue.dart';
import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

Track song(String id, [String? title]) => Track(id: id, title: title ?? id, artist: 'Paper Ferries', origin: TrackOrigin.saavn);

void main() {
  test('songs found later join what is still to come, once each', () {
    final queue = PlayQueue()..replace([song('a'), song('b'), song('c')], [song('a'), song('b'), song('c')]);
    queue.index = 1;
    queue.addToQueue([song('q')]);
    // "b" again, and "c" under another id, are there already.
    expect(queue.mixIn([song('b'), song('x', 'c'), song('d'), song('e')], shuffle: true, random: Random(3)), isTrue);
    expect([for (final t in queue.order.take(3)) t.id], ['a', 'b', 'q']);
    expect(queue.order.skip(3).map((t) => t.id).toSet(), {'c', 'd', 'e'});
    expect(queue.queued, [false, false, true, false, false, false]);
    expect(queue.current!.id, 'b');
    // Turning shuffle off keeps them, after what was there.
    queue.reorder(shuffle: false);
    expect(queue.order.map((t) => t.id), ['a', 'b', 'q', 'c', 'd', 'e']);
    // Unshuffled, they go at the end.
    queue.mixIn([song('f')], shuffle: false);
    expect(queue.order.last.id, 'f');
    expect(queue.mixIn([song('f')], shuffle: false), isFalse);
  });
}
