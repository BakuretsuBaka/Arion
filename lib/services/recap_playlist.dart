import '../l10n/tr.dart';
import 'listening_history.dart';
import 'user_library.dart';

/// The playlist of a year's most played songs, "Your Top Songs 2026".
class RecapPlaylist {
  /// The recap is final from December on, as Spotify's is.
  static bool isReady(int year, DateTime now) => now.year > year || (now.year == year && now.month == 12);

  static Playlist? existing(UserLibrary user, ListeningHistory history, int year) {
    final id = history.recapPlaylistId(year);
    return id == null ? null : user.playlists.where((p) => p.id == id).firstOrNull;
  }

  /// Makes the playlist for [year]; null if it was made before, or there is
  /// too little to make it from. [force] is for someone asking for it.
  static Playlist? make(UserLibrary user, ListeningHistory history, int year, {bool force = false}) {
    if (existing(user, history, year) case final playlist?) return playlist;
    if (!force && history.recapPlaylistId(year) != null) return null;
    final recap = history.recap(year);
    if (recap == null || !recap.isWorthShowing) return null;
    final name = tr('Your Top Songs {0}', ['$year']);
    // Your other device (synced) made it already.
    final same = force ? null : user.playlists.where((p) => p.name == name).firstOrNull;
    if (same != null) {
      history.markRecapPlaylistMade(year, same.id);
      return same;
    }
    final playlist = user.createPlaylist(name, tracks: [for (final s in recap.topSongs) s.track]);
    history.markRecapPlaylistMade(year, playlist.id);
    return playlist;
  }

  /// Makes this year's and last year's once they are ready. Called at start.
  static void makeDue(UserLibrary user, ListeningHistory history, [DateTime? now]) {
    final time = now ?? DateTime.now();
    for (final year in [time.year - 1, time.year]) {
      if (isReady(year, time)) make(user, history, year);
    }
  }
}
