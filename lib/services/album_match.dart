import 'dart:math';
import 'dart:async';

import '../core/featured.dart';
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

  // A song's name without what editions add to it.
  String song(String title) => normalizeName(bareTitle(title).replaceAll(RegExp(r'[(\[][^)\]]*[)\]]|\s-\s.*$'), ''));
  final songs = {for (final s in wanted.songs) song(s.title)}..remove('');

  Future<List<MatchedAlbum>> ask(OnlineSource source) async {
    try {
      final hits = await source.searchAlbums('$artist $title').timeout(const Duration(seconds: 12));
      // A few editions can share the name: each is looked at.
      final albums = hits
          .where((r) =>
              r.kind == ResultKind.collection &&
              r.collectionType == 'album' &&
              normalizeName(r.title) == name &&
              sameArtist(r.subtitle.split(' • ').first, artist))
          .take(3);
      final found = await Future.wait([
        for (final album in albums)
          source.expand(album).timeout(const Duration(seconds: 15)).then<MatchedAlbum?>(
              (tracks) => tracks.isEmpty || tracks.length * 2 < wanted.songs.length ? null : MatchedAlbum(source, album, tracks),
              onError: (_) => null),
      ]);
      return found.nonNulls.toList();
    } catch (_) {
      return const []; // That source is down or slow.
    }
  }

  final found = await Future.wait([for (final source in sources) if (source.suppliesAudio) ask(source)]);
  MatchedAlbum? best;
  // The edition with the most of the wanted songs, then the closest count.
  int shared(MatchedAlbum album) => songs.intersection({for (final t in album.tracks) song(t.title)}).length;
  int off(MatchedAlbum album) => (album.tracks.length - wanted.songs.length).abs();
  for (final album in found.expand((albums) => albums)) {
    // The name and artist alone aren't enough: half of its songs, or of the
    // wanted ones where those are fewer, have to be there too.
    if (songs.isNotEmpty && shared(album) * 2 < min(songs.length, album.tracks.length)) continue;
    if (best == null || shared(album) > shared(best) || (shared(album) == shared(best) && off(album) < off(best))) best = album;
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

  final slots = TaskSlots(4);
  final songs = await Future.wait([
    for (final song in wanted.songs.take(40))
      slots.run(() => findSong('${song.artist} - ${song.title}', sources, duration: song.duration, isrc: song.isrc, album: song.album)).catchError((Object _) => null),
  ]);
  return songs.nonNulls.toList();
}

/// Apple's page title is "Album by Artist" in the store's language.
String albumTitle(String name, String artist) =>
    name.replaceFirst(RegExp('\\s+(by|von|de|par|от)\\s+${RegExp.escape(artist)}.*\$', caseSensitive: false), '').trim();
