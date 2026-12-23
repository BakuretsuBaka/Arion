import 'dart:typed_data';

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
      final own = song.duration == null ? null : _own(song.title, song.artist, song.duration);
      if (own != null) {
        // A link with a query may hold a key, so that one isn't kept.
        final link = songLink(song);
        if (link != null && !Uri.parse(link).hasQuery) user.noteOwnLink(own.id, link);
        tracks[i] = own;
      } else {
        if (cover != null) await user.setCover(song.id, cover);
        final path = user.coverPath(song.id);
        tracks[i] = path == null ? song : song.copyWith(artPath: path);
      }
      changed(was, tracks[i]);
    }

    return waits == null ? list.readFileTags(found, client: client) : list.readFileTags(found, client: client, waits: waits);
  }
}
