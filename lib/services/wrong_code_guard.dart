/// Slows down guessing of a Jam or Wi-Fi sync code by someone else on the
/// same network. The codes stay short so they're easy to type; instead, a
/// device that sends [maxWrong] wrong codes is refused for [lockout].
/// Trying all 65 536 codes then takes days instead of seconds, while a
/// guest who mistypes once or twice notices nothing.
///
/// The lock is per device, so one guesser can't keep everyone else out.
/// Only if wrong codes pour in from many devices at once ([maxWrongTotal])
/// are new devices refused for a while too; devices that already gave the
/// right code (guests in the Jam, a sync in progress) are never refused.
class WrongCodeGuard {
  WrongCodeGuard({
    this.maxWrong = 20,
    this.maxWrongTotal = 200,
    this.lockout = const Duration(minutes: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int maxWrong;
  final int maxWrongTotal;
  final Duration lockout;
  final DateTime Function() _now;

  final Map<String, (int, DateTime)> _wrong = {};
  final Set<String> _trusted = {};
  int _wrongTotal = 0;
  static final _never = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _everyoneUntil = _never;

  /// Whether new devices are being refused right now.
  bool get locked => _now().isBefore(_everyoneUntil);

  /// Whether a connection from [from] (its network address) that gave a
  /// [correct] or wrong code may go ahead. While a device is locked, even
  /// the right code is refused, so a guesser learns nothing.
  bool admit({required bool correct, String from = ''}) {
    if (correct && _trusted.contains(from)) return true;
    final now = _now();
    final (count, until) = _wrong[from] ?? (0, _never);
    if (now.isBefore(until) || now.isBefore(_everyoneUntil)) return false;
    if (correct) {
      _wrong.remove(from);
      _trusted.add(from);
      return true;
    }
    final n = count + 1;
    _wrong[from] = n >= maxWrong ? (0, now.add(lockout)) : (n, until);
    if (++_wrongTotal >= maxWrongTotal) {
      _wrongTotal = 0;
      _wrong.clear(); // keeps the table small when addresses keep changing
      _everyoneUntil = now.add(lockout);
    }
    return false;
  }
}
