import 'dart:math';

/// How loud a song is by its service's own word, for its first play, before
/// Arion has measured it.
class ToldLoudness {
  static final _known = <String, ({double lufs, double peak})>{};

  /// TIDAL's replay gain and peak (1 = full scale). Its own player adds 4 dB
  /// to reach -14 LUFS, so the gain is counted from -18.
  static void tidal(String id, Object? gain, Object? peak) {
    if (gain is! num || peak is! num || gain < -40 || gain > 40 || peak <= 0 || peak > 4) return;
    _known.remove(id);
    _known[id] = (lufs: -18.0 - gain, peak: 20 * log(peak) / ln10);
    if (_known.length > 2000) _known.remove(_known.keys.first);
  }

  static ({double lufs, double peak})? of(String id) => _known[id];
}
