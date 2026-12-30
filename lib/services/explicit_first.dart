import 'dart:async';

import '../core/featured.dart';
import '../core/request_cancellation.dart';
import '../core/track.dart';
import 'flac_first.dart';

/// With "Prefer explicit versions" on, a song not marked explicit is looked up
/// in the sources that mark their songs, and the explicit copy of the same
/// recording is used when there is one. The song itself isn't changed, and it
/// is used whenever the other copy can't be.
///
/// A missing mark alone says nothing: only finding a marked copy does.
class ExplicitFirst {
  ExplicitFirst({
    required bool Function() enabled,
    required List<Future<List<Track>> Function(String query)> Function() searches,
    this.budget = const Duration(seconds: 8),
  })  : _enabled = enabled,
        _searches = searches;

  final bool Function() _enabled;

  /// One for every source that says which of its songs are explicit.
  final List<Future<List<Track>> Function(String query)> Function() _searches;

  /// The longest a song waits for the answer.
  final Duration budget;

  /// Songs no explicit copy was found of.
  final _without = <String>{};

  bool wants(Track t) =>
      _enabled() &&
      !t.explicit &&
      !t.isLocal &&
      !t.isRadio &&
      !t.isPodcast &&
      t.openedFile == null &&
      t.artist != 'Unknown artist' &&
      !const {TrackOrigin.khinsider, TrackOrigin.zophar}.contains(t.origin);

  static final _editionTag = RegExp(
    r'\s*[\(\[]\s*(?:clean|explicit|censored|edited)(?:\s+(?:version|edit))?\s*[\)\]]|\s+-\s+(?:clean|explicit)(?:\s+version)?$',
    caseSensitive: false,
  );

  /// [t] as it is compared: without "(Clean)" and the like in its name.
  static Track _plain(Track t) => Track(
        id: t.id,
        title: t.rawTitle.replaceAll(_editionTag, ''),
        artist: t.rawArtist,
        duration: t.duration,
        origin: t.origin,
        explicit: true,
      );

  /// The explicit copy of [t], or null to use [t] itself.
  Future<Track?> find(Track t, RequestCancellation cancellation) async {
    if (!wants(t) || _without.contains(t.id)) return null;
    final query = '${Track.primaryArtist(t.rawArtist)} ${bareTitle(t.rawTitle.replaceAll(_editionTag, ''))}';
    var failed = false;
    final asked = Future.wait([
      for (final search in _searches())
        search(query).timeout(budget).catchError((Object _) {
          failed = true;
          return <Track>[];
        }),
    ]);
    final results = await Future.any([asked, cancellation.signal.then((_) => <List<Track>>[])]);
    if (cancellation.isCancelled) return null;
    final marked = [for (final list in results) for (final c in list) if (c.explicit) c];
    // The song's own source first, among equally good ones.
    marked.sort((a, b) => (a.origin == t.origin ? 0 : 1) - (b.origin == t.origin ? 0 : 1));
    final plain = {for (final c in marked) _plain(c): c};
    final match = FlacFirst.sameRecording(_plain(t), plain.keys.toList());
    if (match != null) return plain[match];
    // Asked again another time when a source didn't answer.
    if (!failed) _without.add(t.id);
    return null;
  }

  /// The copy found for [t] didn't play: leave the song as it is.
  void failed(String id) => _without.add(id);
}
