import '../core/featured.dart';
import '../core/isrc.dart';
import 'dart:async';

import '../core/request_cancellation.dart';
import '../core/track.dart';
import '../sources/listenfree.dart';
import '../sources/source.dart';
import 'song_match.dart';
import 'soundtrack_match.dart';

/// The same recording on another source, for a song its own source can't
/// play. Playing the wrong thing is worse than an error, so this is much
/// stricter than a playlist import: title and main artist have to match, and
/// the length too where both are known.
///
/// Every source is asked at once, so slow or dead ones don't use up the time,
/// and the first to answer with the right song and length wins.
Future<Track?> findReplacement(Track song, Iterable<OnlineSource> sources) async {
  await for (final track in findReplacements(song, sources)) {
    return track;
  }
  return null;
}

/// Yields candidates as sources answer, so playback can start while slower
/// searches finish. An unknown duration only wins after the verified results.
Stream<Track> findReplacements(Track song, Iterable<OnlineSource> sources) {
  final artist = Track.primaryArtist(song.rawArtist).trim();
  final canSearch = artist.isNotEmpty && artist != 'Unknown artist' &&
      song.rawTitle.trim().isNotEmpty;
  final exactSource = song.origin == TrackOrigin.saavn && song.id.startsWith('saavn:')
      ? sources.whereType<ListenFreeSource>().firstOrNull
      : null;
  final soundtrackSource = sources.where((source) => isSoundtrackPeer(song.origin, source)).firstOrNull;
  if (!canSearch && exactSource == null && soundtrackSource == null) {
    return const Stream.empty();
  }
  // Asked without the guests: JioSaavn finds nothing for some songs with them.
  final query = '$artist - ${bareTitle(song.rawTitle)}';
  final wanted = song.duration;
  final cancellation = RequestCancellation();
  final seen = {song.uri};
  const limit = 3;
  var emitted = 0;
  late final StreamController<Track> results;

  Future<List<Track>> ask(OnlineSource source) async {
    try {
      final request = RequestCancellation();
      unawaited(cancellation.signal.then((_) => request.cancel()));
      final hits = await request.run(() => source.search(query))
          .timeout(source is ListenFreeSource ? ListenFreeSource.requestTimeout : const Duration(seconds: 12))
          .whenComplete(request.cancel);
      final fitting = <(Track, double, int)>[];
      for (final (index, hit) in hits.indexed) {
        final track = hit.track;
        if (hit.kind != ResultKind.track || track == null ||
            !track.isPlayable || track.uri == song.uri) {
          continue;
        }
        if (wanted != null && track.duration != null &&
            (wanted - track.duration!).abs() > const Duration(seconds: 7)) {
          continue;
        }
        final exact = Isrcs.same(Isrcs.of(song.id), track.id, wanted, track.duration);
        final score = exact ? 2.0 : matchScore(query, track, duration: wanted);
        if (exact || score >= 0.9 && sameNames(song, track)) fitting.add((track, score, index));
      }
      fitting.sort((a, b) {
        final byScore = b.$2.compareTo(a.$2);
        return byScore == 0 ? a.$3.compareTo(b.$3) : byScore;
      });
      return [for (final (track, _, _) in fitting) track];
    } catch (_) {
      return const []; // That source is down or slow.
    }
  }

  void offer(Track? track) {
    if (track == null || cancellation.isCancelled || emitted >= limit ||
        !seen.add(track.uri)) {
      return;
    }
    results.add(track);
    emitted++;
    if (emitted == limit) {
      cancellation.cancel();
      unawaited(results.close());
    }
  }

  Future<void> offerExact() async {
    if (exactSource == null && soundtrackSource == null) return;
    final request = RequestCancellation();
    unawaited(cancellation.signal.then((_) => request.cancel()));
    try {
      final exact = exactSource != null
          ? await request.run(() => exactSource.songById(song.id.substring('saavn:'.length)))
              .timeout(ListenFreeSource.requestTimeout)
          : await request.run(() => findSoundtrackTrack(song, soundtrackSource!))
              .timeout(const Duration(seconds: 13));
      offer(exact);
    } catch (_) {
      // Text searches are already running if the catalog lookup is unavailable.
    } finally {
      request.cancel();
    }
  }

  results = StreamController<Track>(onCancel: cancellation.cancel, onListen: () async {
    final exact = offerExact();
    // Give the direct catalog match first choice for up to five seconds.
    final priority = exact.timeout(const Duration(seconds: 5), onTimeout: () {});
    final deferred = await Future.wait([
      for (final source in sources)
        if (canSearch && source.suppliesAudio && source.id != song.origin.name && source != soundtrackSource)
          ask(source).then((tracks) async {
            await priority;
            final certain = tracks.where((t) => wanted == null || t.duration != null);
            offer(certain.firstOrNull);
            return (
              certain.skip(1),
              tracks.where((t) => wanted != null && t.duration == null),
            );
          }),
    ]);
    await exact;
    for (final (tracks, _) in deferred) {
      for (final track in tracks) {
        offer(track);
      }
    }
    for (final (_, tracks) in deferred) {
      for (final track in tracks) {
        offer(track);
      }
    }
    if (!results.isClosed) unawaited(results.close());
  });
  return results.stream;
}
