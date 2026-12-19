/// Shift the highest boosted band to 0 dB. Preserve the relative gains
/// wherever possible within the player's -12 dB slider limit.
List<int> removeEqBoosts(List<int> gains) {
  final peak = gains.fold<int>(0, (a, b) => a > b ? a : b);
  return [for (final gain in gains) (gain - peak).clamp(-12, 0).toInt()];
}
