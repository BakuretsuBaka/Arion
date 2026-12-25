import '../core/track.dart';
import '../sources/musify.dart';
import 'artwork_cache.dart';
import 'player.dart';
import 'user_library.dart';

/// Musify's covers are small. The large one found for [song] becomes its cover
/// wherever it shows, not only in the large player.
Future<void> useLargeCover(Track song, {required UserLibrary user, required PlayerService player, ArtworkCache? cache, Future<String?> Function(Track) find = MusifySource.largeCover}) async {
  final url = await find(song);
  if (url == null) return;
  // Only a picture that arrived replaces the one that works.
  if (cache != null) {
    try {
      await cache.cache(url, forDisplay: true);
    } catch (_) {
      return;
    }
    if (cache.pathFor(url) == null) return;
  }
  user.setArtUrl(song.id, url);
  final queued = player.queue.where((t) => t.id == song.id && t.artUrl != url).firstOrNull;
  if (queued != null) player.refreshTrack(queued.copyWith(artUrl: url));
}
