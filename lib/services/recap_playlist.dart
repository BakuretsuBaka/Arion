import '../l10n/tr.dart';
import 'listening_history.dart';
import 'user_library.dart';

/// The playlist of a year's most played songs, "Your Top Songs 2026". Like
/// Spotify's, it is made once a year, in the recap's season.
class RecapPlaylist {
  /// The year whose recap [now] is the time for: from December 15 to
  /// January 15, which still looks back on the year that ended. Else null.
  static int? seasonYear(DateTime now) => switch (now.month) {
    DateTime.december when now.day >= 15 => now.year,
    DateTime.january when now.day <= 15 => now.year - 1,
    _ => null,
  };

  /// The newest year whose recap has come out: a year has none before its
  /// December 15.
  static int latestOut(DateTime now) => now.month == DateTime.december && now.day >= 15 ? now.year : now.year - 1;

  /// The recap exists in its season only, and only with listening history and
  /// smart playlists on.
  static bool isSeason(DateTime now, {bool history = true, bool smart = true}) => seasonYear(now) != null && history && smart;

  static Playlist? existing(UserLibrary user, ListeningHistory history, int year) {
    final id = history.recapPlaylistId(year);
    return id == null ? null : user.playlists.where((p) => p.id == id).firstOrNull;
  }

  /// Makes the season's playlist, once: one deleted on purpose
  /// stays gone. Called when Arion starts. Null when there is nothing to do.
  static Playlist? makeDue(UserLibrary user, ListeningHistory history, {DateTime? now, bool recording = true, bool smart = true}) {
    final time = now ?? DateTime.now();
    final year = seasonYear(time);
    if (year == null || !isSeason(time, history: recording, smart: smart) || history.recapPlaylistId(year) != null) return null;
    final recap = history.recap(year);
    if (recap == null || !recap.isWorthShowing) return null;
    // The same id on every device: the one a paired device made is this one,
    // whatever it is called or in which language, and yours with the same
    // name is never mistaken for it.
    final id = 'pl_top_songs_$year';
    final same = user.playlists.where((p) => p.id == id).firstOrNull;
    if (same != null) {
      history.markRecapPlaylistMade(year, same.id);
      return same;
    }
    final playlist = user.createPlaylist(
      tr('Your Top Songs {0}', ['$year']),
      tracks: [for (final s in recap.topSongs) s.track],
      id: id,
    );
    history.markRecapPlaylistMade(year, playlist.id);
    return playlist;
  }
}
