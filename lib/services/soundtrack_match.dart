import '../core/game_soundtrack.dart';
import '../core/track.dart';
import '../sources/khinsider.dart';
import '../sources/source.dart';
import '../sources/zophar.dart';

bool isSoundtrackPeer(TrackOrigin origin, OnlineSource source) =>
    (origin == TrackOrigin.khinsider && source is ZopharSource) ||
    (origin == TrackOrigin.zophar && source is KhinsiderSource);

/// Look up an original game rip by game, platform, track title and duration.
/// A wrong platform or version often has the same track titles.
Future<Track?> findSoundtrackTrack(Track original, OnlineSource source) async {
  final platform =
      original.gameRipPlatform ??
      (original.origin == TrackOrigin.khinsider
          ? khinsiderGamePlatform(
              original.album,
              original.albumId,
              requireGameripSlug: true,
            )
          : null);
  final length = original.duration;
  final game = soundtrackName(original.album);
  final title = soundtrackName(original.rawTitle);
  if (platform == null ||
      length == null ||
      length <= Duration.zero ||
      game.isEmpty ||
      game == 'unknown album' ||
      title.isEmpty) {
    return null;
  }

  final albums = await source.searchAlbums(original.album);
  final candidates = albums
      .where((album) {
        if (soundtrackName(album.title) != game || album.collectionId == null) {
          return false;
        }
        final description = album.subtitle.split(' • ').first;
        if (source is ZopharSource) {
          return gamePlatform(description) == platform;
        }
        if (description != 'Gamerip') return false;
        final hint = khinsiderGamePlatform(album.title, album.collectionId);
        return hint == null || hint == platform;
      })
      .take(4)
      .toList();
  if (candidates.length > 3) return null;
  final lists = await Future.wait([
    for (final album in candidates)
      source.expand(album).catchError((Object _) => const <Track>[]),
  ]);

  final matches = <String, Track>{};
  final tolerance = length < const Duration(seconds: 15)
      ? const Duration(seconds: 1)
      : const Duration(seconds: 3);
  for (final track in lists.expand((tracks) => tracks)) {
    final duration = track.duration;
    if (track.uri == null ||
        track.uri == original.uri ||
        track.gameRipPlatform != platform ||
        soundtrackName(track.album) != game ||
        soundtrackName(track.rawTitle) != title ||
        duration == null ||
        duration <= Duration.zero ||
        (duration - length).abs() > tolerance) {
      continue;
    }
    matches[track.uri!] = track;
  }
  return matches.length == 1 ? matches.values.single : null;
}
