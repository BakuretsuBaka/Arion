import '../core/featured.dart';
import '../core/isrc.dart';
import 'dart:async';

import '../core/request_cancellation.dart';
import '../core/track.dart';
import '../sources/resolver.dart';
import '../sources/source.dart';
import 'song_match.dart';

/// A source that has songs as FLAC, and how to ask it.
typedef FlacSource = ({
  TrackOrigin origin,
  Future<List<OnlineResult>> Function(String query) search,
  Future<ResolvedStream> Function(Track song) stream,
});

/// With "Prefer FLAC" on, a song from any source is looked up on those that
/// have FLAC (HiFi and NetEase), in the order you gave your sources, and the
/// first lossless copy of the very same recording is used. A song from one of
/// them is asked for there first. The song itself isn't changed: it stays
/// yours, from its own source, which is used whenever there is no FLAC.
class FlacFirst {
  FlacFirst({
    required List<FlacSource> Function() sources,
    this.budget = const Duration(seconds: 8),
    this.rest = const Duration(minutes: 10),
    DateTime Function()? now,
  })  : _sources = sources,
        _now = now ?? DateTime.now;

  /// Those switched on, in your order; none while this is off.
  final List<FlacSource> Function() _sources;
  final DateTime Function() _now;

  /// The longest a song waits for one source.
  final Duration budget;

  /// How long a source is left alone after failing, so that an outage doesn't
  /// delay every song.
  final Duration rest;

  final _restUntil = <TrackOrigin, DateTime>{};

  /// Songs a source has no lossless copy of.
  final _without = <(TrackOrigin, String)>{};

  /// Whether a FLAC of [t] should be looked for. Game soundtracks bring their
  /// own.
  bool wants(Track t) =>
      !t.isLocal &&
      !t.isRadio &&
      !t.isPodcast &&
      t.openedFile == null &&
      t.artist != 'Unknown artist' &&
      !const {TrackOrigin.khinsider, TrackOrigin.zophar}.contains(t.origin) &&
      !(t.uri?.toLowerCase().endsWith('.flac') ?? false) &&
      _sources().isNotEmpty;

  /// The FLAC of [t] and where to play it from, or null to use [t] itself.
  Future<({Track track, ResolvedStream stream})?> find(Track t, RequestCancellation cancellation) async {
    if (!wants(t)) return null;
    final sources = _sources();
    for (final s in [...sources.where((s) => s.origin == t.origin), ...sources.where((s) => s.origin != t.origin)]) {
      if (_without.contains((s.origin, t.id)) || _now().isBefore(_restUntil[s.origin] ?? DateTime(0))) continue;
      final found = await _ask(s, t, cancellation);
      if (found != null || cancellation.isCancelled) return found;
    }
    return null;
  }

  Future<({Track track, ResolvedStream stream})?> _ask(FlacSource source, Track t, RequestCancellation cancellation) async {
    final lookup = RequestCancellation();
    unawaited(cancellation.signal.then((_) => lookup.cancel()));
    try {
      return await Future.any([
        lookup.run(() => _look(source, t)).timeout(budget),
        cancellation.signal.then((_) => null),
      ]);
    } catch (_) {
      if (!cancellation.isCancelled) failed(source.origin);
      return null;
    } finally {
      lookup.cancel();
    }
  }

  /// [source] didn't deliver: leave it for a while.
  void failed(TrackOrigin source) => _restUntil[source] = _now().add(rest);

  Future<({Track track, ResolvedStream stream})?> _look(FlacSource source, Track t) async {
    final Track? match;
    if (t.origin == source.origin) {
      match = t;
    } else {
      final results = await source.search('${Track.primaryArtist(t.rawArtist)} ${bareTitle(t.rawTitle)}');
      match = sameRecording(t, [for (final r in results) ?r.track]);
    }
    if (match != null) {
      final stream = await source.stream(match);
      if (stream.lossless) return (track: match, stream: stream);
    }
    _without.add((source.origin, t.id));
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
