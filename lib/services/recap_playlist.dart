import '../l10n/tr.dart';
import 'listening_history.dart';
import 'user_library.dart';

/// The playlist of a year's most played songs, "Your Top Songs 2026". Like
/// Spotify's, it is made once a year, in December.
class RecapPlaylist {
  /// The recap exists in December only, and only with listening history and
  /// smart playlists on.
  static bool isSeason(DateTime now, {bool history = true, bool smart = true}) => now.month == 12 && history && smart;

  static Playlist? existing(UserLibrary user, ListeningHistory history, int year) {
    final id = history.recapPlaylistId(year);
    return id == null ? null : user.playlists.where((p) => p.id == id).firstOrNull;
  }

  /// Makes this year's playlist in December, once: one deleted on purpose
  /// stays gone. Called when Arion starts. Null when there is nothing to do.
  static Playlist? makeDue(UserLibrary user, ListeningHistory history, {DateTime? now, bool recording = true, bool smart = true}) {
    final time = now ?? DateTime.now();
    final year = time.year;
    if (!isSeason(time, history: recording, smart: smart) || history.recapPlaylistId(year) != null) return null;
    final recap = history.recap(year);
    if (recap == null || !recap.isWorthShowing) return null;
    final name = tr('Your Top Songs {0}', ['$year']);
    // Your other device (synced) made it already.
    final same = user.playlists.where((p) => p.name == name).firstOrNull;
    if (same != null) {
      history.markRecapPlaylistMade(year, same.id);
      return same;
    }
    final playlist = user.createPlaylist(name, tracks: [for (final s in recap.topSongs) s.track]);
    history.markRecapPlaylistMade(year, playlist.id);
    return playlist;
  }
}
