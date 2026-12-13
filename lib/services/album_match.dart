import 'dart:async';

import '../core/names.dart';
import '../core/task_slots.dart';
import '../core/track.dart';
import '../sources/source.dart';
import 'playlist_import.dart';
import 'song_match.dart';

/// A matching album result, together with the source it belongs to.
class MatchedAlbum {
  const MatchedAlbum(this.source, this.result, this.tracks);

  final OnlineSource source;
  final OnlineResult result;
  final List<Track> tracks;
}

/// Finds the same album from the user's enabled sources and keeps the source
/// result so the caller can open that album as one of its own collections.
Future<MatchedAlbum?> findAlbumResult(ImportedList wanted, List<OnlineSource> sources) async {
  if (wanted.songs.isEmpty) return null;
  final artist = Track.primaryArtist(wanted.songs.first.artist);
  final title = albumTitle(wanted.name, artist);
  final name = normalizeName(title);

  Future<MatchedAlbum?> ask(OnlineSource source) async {
    try {
      final hits = await source.searchAlbums('$artist $title').timeout(const Duration(seconds: 12));
      final album = hits
          .where((r) =>
              r.kind == ResultKind.collection &&
              r.collectionType == 'album' &&
              normalizeName(r.title) == name &&
              sameArtist(r.subtitle.split(' • ').first, artist))
          .firstOrNull;
      if (album == null) return null;
      final tracks = await source.expand(album).timeout(const Duration(seconds: 15));
      if (tracks.isEmpty || tracks.length * 2 < wanted.songs.length) return null;
      return MatchedAlbum(source, album, tracks);
    } catch (_) {
      return null; // That source is down or slow.
    }
  }

  final found = await Future.wait([for (final source in sources) ask(source)]);
  MatchedAlbum? best;
  int off(MatchedAlbum album) => (album.tracks.length - wanted.songs.length).abs();
  for (final album in found.nonNulls) {
    if (best == null || off(album) < off(best)) best = album;
  }
  return best;
}

/// An album in the user's sources, for a link to it on a service Arion can't
/// play from.
///
/// [sources] are asked at once; of those that have an album of that name by
/// that artist, the one with the song count closest to the link's is taken,
/// the earlier source on a tie. When none has it, its songs are looked for one
/// by one. Empty when nothing is found.
Future<List<Track>> findAlbum(ImportedList wanted, List<OnlineSource> sources) async {
  if (wanted.songs.isEmpty) return const [];
  final album = await findAlbumResult(wanted, sources);
  if (album != null) return album.tracks;

  final artist = Track.primaryArtist(wanted.songs.first.artist);
  final slots = TaskSlots(4);
  final songs = await Future.wait([
    for (final song in wanted.songs.take(40))
      slots.run(() => findSong('${song.artist} - ${song.title}', sources, duration: song.duration)).catchError((Object _) => null),
  ]);
  return songs.nonNulls.toList();
}

/// Apple's page title is "Album by Artist" in the store's language.
String albumTitle(String name, String artist) =>
    name.replaceFirst(RegExp('\\s+(by|von|de|par|от)\\s+${RegExp.escape(artist)}.*\$', caseSensitive: false), '').trim();
