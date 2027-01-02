import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'listening_history.dart';
import 'recap_playlist.dart';
import 'settings.dart';
import 'user_library.dart';

/// The season's recap: whether it is ready, whether you were told and have been
/// through it, and its Top Songs playlist with the cover drawn for it.
class RecapSeason extends ChangeNotifier {
  RecapSeason(this._prefs, this._user, this._history, this._settings, {this.drawCover, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final SharedPreferences _prefs;
  final UserLibrary _user;
  final ListeningHistory _history;
  final SettingsService _settings;
  final DateTime Function() _now;

  /// A picture for the year's playlist, from how often its songs were played.
  final Future<Uint8List> Function(int year, List<int> plays)? drawCover;

  int? _ready, _told;
  bool _drawing = false;

  /// The year looked back on, while its recap is there to see.
  int? get year {
    final now = _now();
    return _ready == RecapPlaylist.seasonYear(now) && RecapPlaylist.isSeason(now, history: _settings.recordHistory, smart: _settings.smartPlaylists) ? _ready : null;
  }

  /// You have been through to its last page.
  bool get done => year != null && _prefs.getInt('recapDoneYear') == year;

  /// It is ready and you haven't heard: once a year.
  bool get toAnnounce => year != null && !done && _prefs.getInt('recapAnnouncedYear') != year;

  /// The year's Top Songs, unless you deleted it.
  Playlist? get topSongs => year == null ? null : RecapPlaylist.existing(_user, _history, year!);

  void announced() {
    if (year case final y?) _prefs.setInt('recapAnnouncedYear', y);
  }

  void finish(int shown) {
    if (shown != year || done) return;
    _prefs.setInt('recapDoneYear', shown);
    notifyListeners();
  }

  /// Called at start and whenever history or settings change.
  void refresh() {
    final now = _now();
    final season = RecapPlaylist.isSeason(now, history: _settings.recordHistory, smart: _settings.smartPlaylists);
    if (season) {
      RecapPlaylist.makeDue(_user, _history, now: now, recording: _settings.recordHistory, smart: _settings.smartPlaylists);
      // Cleared: there is nothing left to look back on.
      if (_history.isEmpty) _ready = null;
      final due = RecapPlaylist.seasonYear(now)!;
      if (_ready != due && (_history.recap(due)?.isWorthShowing ?? false)) _ready = due;
    }
    // Also gone again, with a setting turned off.
    if (year != _told) {
      _told = year;
      notifyListeners();
    }
    if (year case final y?) unawaited(_cover(y));
  }

  /// Drawn once; a picture already there, yours or another device's, stays.
  Future<void> _cover(int year) async {
    final draw = drawCover, playlist = RecapPlaylist.existing(_user, _history, year);
    if (draw == null || playlist == null || _drawing || _prefs.getInt('recapCoverYear') == year) return;
    _drawing = true;
    try {
      if (playlist.cover == null) {
        final songs = _history.recap(year)?.topSongs ?? const [];
        final picture = await draw(year, [for (final s in songs) s.plays]);
        if (playlist.cover == null) await _user.setPlaylistCover(playlist, picture, ext: 'png');
        notifyListeners();
      }
      await _prefs.setInt('recapCoverYear', year);
      _drawing = false;
    } catch (e) {
      // Left as drawing: tried again at the next start, not after every song.
      debugPrint('Could not draw the Top Songs cover: $e');
    }
  }
}
