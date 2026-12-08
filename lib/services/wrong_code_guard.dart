/// Slows down guessing of a Jam or Wi-Fi sync code by someone else on the
/// same network. The codes stay short so they're easy to type; instead,
/// after [maxWrong] wrong codes every connection is refused for [lockout].
/// Trying all 65 536 codes then takes days instead of seconds, while a
/// guest who mistypes once or twice notices nothing.
class WrongCodeGuard {
  WrongCodeGuard({
    this.maxWrong = 20,
    this.lockout = const Duration(minutes: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int maxWrong;
  final Duration lockout;
  final DateTime Function() _now;
  int _wrong = 0;
  DateTime _until = DateTime.fromMillisecondsSinceEpoch(0);

  bool get locked => _now().isBefore(_until);

  /// Whether a connection that gave a [correct] or wrong code may go ahead.
  /// While locked, even the right code is refused, so a guesser learns
  /// nothing.
  bool admit({required bool correct}) {
    if (locked) return false;
    if (correct) return true;
    if (++_wrong >= maxWrong) {
      _wrong = 0;
      _until = _now().add(lockout);
    }
    return false;
  }
}
