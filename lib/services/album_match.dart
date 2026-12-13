import 'dart:async';

import '../core/names.dart';
import '../core/task_slots.dart';
import '../core/track.dart';
import '../sources/source.dart';
import 'playlist_import.dart';
import 'song_match.dart';

/// An album in the user's sources, for a link to it on a service Arion can't
/// play from.
///
/// [sources] are asked at once; of those that have an album of that name by
/// that artist, the one with the song count closest to the link's is taken,
/// the earlier source on a tie. When none has it, its songs are looked for one
/// by one. Empty when nothing is found.
Future<List<Track>> findAlbum(ImportedList wanted, List<OnlineSource> sources) async {
  if (wanted.songs.isEmpty) return const [];
  final artist = Track.primaryArtist(wanted.songs.first.artist);
  final title = albumTitle(wanted.name, artist);
  final name = normalizeName(title);

  Future<List<Track>> ask(OnlineSource source) async {
    try {
      final hits = await source.searchAlbums('$artist $title').timeout(const Duration(seconds: 12));
      final album = hits
          .where((r) => r.kind == ResultKind.collection && normalizeName(r.title) == name && sameArtist(r.subtitle.split(' • ').first, artist))
          .firstOrNull;
      if (album == null) return const [];
      return await source.expand(album).timeout(const Duration(seconds: 15));
    } catch (_) {
      return const []; // That source is down or slow.
    }
  }

  final found = await Future.wait([for (final s in sources) ask(s)]);
  var best = const <Track>[];
  int off(List<Track> tracks) => (tracks.length - wanted.songs.length).abs();
  for (final tracks in found) {
    // Less than half of it is a single or a sampler of the same name.
    if (tracks.length * 2 >= wanted.songs.length && tracks.isNotEmpty && (best.isEmpty || off(tracks) < off(best))) best = tracks;
  }
  if (best.isNotEmpty) return best;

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
