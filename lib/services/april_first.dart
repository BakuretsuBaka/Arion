import 'package:shared_preferences/shared_preferences.dart';

import '../core/track.dart';

/// Once a year, on the first of April by this device's calendar, the first
/// song you play has a certain other one in front of it. The player does the
/// rest: it isn't history, and skipping it gets you your song.
class AprilFirst {
  AprilFirst(this._prefs, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final SharedPreferences _prefs;
  final DateTime Function() _now;
  static const _key = 'aprilFirstYear';

  bool get due {
    final today = _now();
    return today.month == DateTime.april && today.day == 1 && _prefs.getInt(_key) != today.year;
  }

  /// Whether [t] is that song, from whichever source.
  static bool isIt(Track t) =>
      t.remix == null &&
      t.title.toLowerCase().startsWith('never gonna give you up') &&
      !_another.hasMatch(t.title) &&
      t.artist.toLowerCase().contains('rick astley');
  static final _another = RegExp(r'instrumental|karaoke|remix|cover|live|piano|acoustic', caseSensitive: false);

  /// It has started: not again until next year.
  void done() => _prefs.setInt(_key, _now().year);

  /// A new one each time, so that it is told apart from the same song of yours.
  Track song() => Track(
        id: 'yt:lYBUbBu4W08',
        title: 'Never Gonna Give You Up',
        artist: 'Rick Astley',
        album: 'Never Gonna Give You Up',
        origin: TrackOrigin.youtube,
        artUrl: 'https://i.ytimg.com/vi/lYBUbBu4W08/hqdefault.jpg',
        duration: const Duration(seconds: 214),
        uri: 'ytdlp:https://music.youtube.com/watch?v=lYBUbBu4W08',
        pageUrl: 'https://music.youtube.com/watch?v=lYBUbBu4W08',
        downloadExtension: 'm4a',
      );
}
