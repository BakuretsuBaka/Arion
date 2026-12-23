import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/track.dart';
import '../sources/page_playlist.dart';
import 'sharing.dart';
import 'song_match.dart';
import 'user_library.dart';

/// The songs of a page's list, filled in from their files. A song you have as
/// your own file is that file.
class PageSongs {
  PageSongs(this.list, this.user, {Iterable<Track> ownFiles = const []})
      : tracks = List.of(list.tracks),
        _own = librarySongLookup(ownFiles, hasFile: (_) => true, isLiked: user.isLiked);

  final PagePlaylist list;
  final UserLibrary user;
  final LibrarySongLookup _own;
  final List<Track> tracks;

  Future<void> fill({required void Function(Track was, Track now) changed, http.Client? client, List<Duration>? waits}) {
    Future<void> found(int i, Track song, Uint8List? cover) async {
      final was = tracks[i];
      tracks[i] = await _filled(song, cover, user, _own);
      // One liked or listed before its details came gets them too.
      if (tracks[i].id == was.id) user.applyFileTags(tracks[i]);
      changed(was, tracks[i]);
    }

    return waits == null ? list.readFileTags(found, client: client) : list.readFileTags(found, client: client, waits: waits);
  }

  /// A song read again when it was played, for a list still on screen.
  static final readLater = ValueNotifier<({String id, Track now})?>(null);

  /// [t], whose file couldn't be read before, as it is now; null when it still
  /// can't be or there is nothing to read.
  static Future<Track?> readAgain(Track t, UserLibrary user, Iterable<Track> ownFiles, {http.Client? client}) async {
    if (!PagePlaylist.unread(t)) return null;
    final read = await PagePlaylist.readTags(t, client: client);
    if (read == null) return null;
    final own = librarySongLookup(ownFiles, hasFile: (_) => true, isLiked: user.isLiked);
    final now = await _filled(read.track, read.cover, user, own);
    if (now.id == t.id) user.applyFileTags(now);
    readLater.value = (id: t.id, now: now);
    return now;
  }

  /// [song] as it is listed: your own file of it, or with its file's cover.
  static Future<Track> _filled(Track song, Uint8List? cover, UserLibrary user, LibrarySongLookup lookup) async {
    // One you liked or listed stays that song, so it is still known as liked.
    final kept = user.uses(song.id) || user.isLiked(song);
    final own = kept || song.duration == null ? null : lookup(song.title, song.artist, song.duration);
    if (own != null) {
      // A link with a query may hold a key, so that one isn't kept.
      user.noteOwnCopy(own.id, song);
      final link = songLink(song);
      if (link != null && !Uri.parse(link).hasQuery) user.noteOwnLink(own.id, link);
      return own;
    }
    // A cover it has already, perhaps one you chose, stays.
    if (cover != null && user.coverPath(song.id) == null) await user.setCover(song.id, cover);
    final path = user.coverPath(song.id);
    return path == null ? song : song.copyWith(artPath: path);
  }
}
