/// How often songs were played, as their source said when it listed them.
/// Kept for this run only: the number is the source's and goes stale.
class PlayCounts {
  static final _known = <String, int>{};

  static void remember(String id, Object? count) {
    final n = count is int ? count : int.tryParse('${count ?? ''}');
    if (n == null || n <= 0) return;
    _known.remove(id);
    _known[id] = n;
    if (_known.length > 5000) _known.remove(_known.keys.first);
  }

  static int? of(String id) => _known[id];

  /// "950", "12K", "1.2M".
  static String short(int n) {
    for (final (size, mark) in const [(1000000000, 'B'), (1000000, 'M'), (1000, 'K')]) {
      if (n < size) continue;
      final value = n / size;
      // Cut, not rounded: 999,999 is not "1000K".
      final text = value < 10 ? ((value * 10).floor() / 10).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '') : '${value.floor()}';
      return '$text$mark';
    }
    return '$n';
  }
}
