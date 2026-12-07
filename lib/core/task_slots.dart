import 'dart:async';
import 'dart:collection';

class TaskSlots {
  TaskSlots(this.max, {this.gap = Duration.zero});
  final int max;

  /// How long a slot stays taken after its task ends.
  final Duration gap;
  int _running = 0;
  final _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= max) {
      // The slot is handed over by _release, already counted.
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    } else {
      _running++;
    }
    try {
      return await task();
    } finally {
      if (gap == Duration.zero) {
        _release();
      } else {
        Timer(gap, _release);
      }
    }
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
    } else {
      _running--;
    }
  }
}
