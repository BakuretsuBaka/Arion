import 'track.dart';

/// Count every entry, including repeats. Streams may have no known end.
String queueSummary(Iterable<Duration?> durations, {String Function(int)? countLabel}) {
  var count = 0;
  var total = Duration.zero;
  var incomplete = false;
  for (final duration in durations) {
    count++;
    if (duration == null || duration <= Duration.zero) {
      incomplete = true;
    } else {
      total += duration;
    }
  }
  final label = countLabel?.call(count) ?? '$count';
  if (total == Duration.zero) return label;
  return '$label · ${formatDuration(total)}${incomplete ? '+' : ''}';
}
