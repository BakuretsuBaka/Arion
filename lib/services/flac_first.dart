import '../core/featured.dart';
import '../core/isrc.dart';
import 'dart:async';

import '../core/request_cancellation.dart';
import '../core/track.dart';
import '../sources/resolver.dart';
import '../sources/source.dart';
import 'song_match.dart';

/// With "Prefer FLAC" on and HiFi enabled, a song from any source is looked
/// up on HiFi first and its lossless copy used when the very same recording is
/// there. The song itself isn't changed: it stays yours, from its own source,
/// and that source is used whenever HiFi can't give the FLAC.
class FlacFirst {
  FlacFirst({
    required bool Function() enabled,
    required Future<List<OnlineResult>> Function(String query) search,
    required Future<ResolvedStream> Function(Track song) stream,
    this.budget = const Duration(seconds: 8),
    this.rest = const Duration(minutes: 10),
    DateTime Function()? now,
  })  : _enabled = enabled,
        _search = search,
        _stream = stream,
        _now = now ?? DateTime.now;

  final bool Function() _enabled;
  final Future<List<OnlineResult>> Function(String query) _search;
  final Future<ResolvedStream> Function(Track song) _stream;
  final DateTime Function() _now;

  /// The longest a song waits for HiFi before playing from its own source.
  final Duration budget;

  /// How long HiFi is left alone after failing, so that an outage doesn't
  /// delay every song.
  final Duration rest;

  DateTime _restUntil = DateTime(0);

  /// Songs HiFi has no lossless copy of.
  final _without = <String>{};

  /// Whether [t] should be looked for on HiFi. Game soundtracks bring their
  /// own FLAC.
  bool wants(Track t) =>
      _enabled() &&
      !t.isLocal &&
      !t.isRadio &&
      !t.isPodcast &&
      t.openedFile == null &&
      t.artist != 'Unknown artist' &&
      !const {TrackOrigin.hifi, TrackOrigin.khinsider, TrackOrigin.zophar}.contains(t.origin) &&
      !(t.uri?.toLowerCase().endsWith('.flac') ?? false);

  /// The HiFi copy of [t] and where to play it from, or null to use [t] itself.
  Future<({Track track, ResolvedStream stream})?> find(Track t, RequestCancellation cancellation) async {
    if (!wants(t) || _without.contains(t.id) || _now().isBefore(_restUntil)) return null;
    final lookup = RequestCancellation();
    unawaited(cancellation.signal.then((_) => lookup.cancel()));
    try {
      return await Future.any([
        lookup.run(() => _look(t)).timeout(budget),
        cancellation.signal.then((_) => null),
      ]);
    } catch (_) {
      if (!cancellation.isCancelled) failed();
      return null;
    } finally {
      lookup.cancel();
    }
  }

  /// HiFi didn't deliver: leave it for a while.
  void failed() => _restUntil = _now().add(rest);

  Future<({Track track, ResolvedStream stream})?> _look(Track t) async {
    final artist = Track.primaryArtist(t.rawArtist);
    final results = await _search('$artist ${bareTitle(t.rawTitle)}');
    final match = sameRecording(t, [for (final r in results) ?r.track]);
    if (match != null) {
      final stream = await _stream(match);
      if (stream.lossless) return (track: match, stream: stream);
    }
    _without.add(t.id);
    return null;
  }

  /// The candidate that is [song] itself: same title (versions included) and
  /// artist, and the same length to a few seconds. A near miss would play the
  /// wrong thing, so without both lengths only an exact name counts.
  static Track? sameRecording(Track song, List<Track> candidates) {
    final name = '${Track.primaryArtist(song.rawArtist)} - ${song.rawTitle}';
    final isrc = Isrcs.of(song.id);
    for (final c in candidates) {
      if (Isrcs.same(isrc, c.id, song.duration, c.duration)) return c;
    }
    Track? best;
    var bestScore = 0.0;
    for (final c in candidates) {
      final a = song.duration, b = c.duration;
      final timed = a != null && b != null && a > Duration.zero;
      if (timed && (a - b).abs() > const Duration(seconds: 3)) continue;
      // Explicit and clean editions share a name: keep to the song's own.
      // An explicit song is never swapped for the clean edit.
      if (song.explicit && !c.explicit) continue;
      final score = matchScore(name, c) + (c.explicit == song.explicit ? 0.01 : 0);
      if (score < (timed ? 0.9 : 0.999) || score <= bestScore || !sameNames(song, c)) continue;
      best = c;
      bestScore = score;
    }
    return best;
  }
}
