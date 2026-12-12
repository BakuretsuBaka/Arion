import 'dart:async';

import '../core/track.dart';
import '../sources/source.dart';
import 'song_match.dart';

/// The same recording on another source, for a song its own source can't
/// play. Playing the wrong thing is worse than an error, so this is much
/// stricter than a playlist import: title and main artist have to match, and
/// the length too where both are known.
///
/// Every source is asked at once, so slow or dead ones don't use up the time,
/// and the first to answer with the right song and length wins.
Future<Track?> findReplacement(Track song, Iterable<OnlineSource> sources) async {
  final artist = song.artist.split(RegExp(r'[,;&]| feat\.? | ft\.? ', caseSensitive: false)).first.trim();
  if (artist.isEmpty || artist == 'Unknown artist' || song.title.trim().isEmpty) return null;
  final query = '$artist - ${song.title}';
  final wanted = song.duration;

  Future<Track?> ask(OnlineSource source) async {
    try {
      final results = await source.search(query).timeout(const Duration(seconds: 12));
      final fitting = [
        for (final r in results)
          if (r.track case final t? when r.kind == ResultKind.track && t.isPlayable && t.uri != song.uri)
            if (wanted == null || t.duration == null || (wanted - t.duration!).abs() <= const Duration(seconds: 7)) t,
      ];
      final best = bestMatch(query, fitting, duration: wanted);
      return best != null && matchScore(query, best, duration: wanted) >= 0.9 ? best : null;
    } catch (_) {
      return null; // That source is down or slow.
    }
  }

  final searches = [for (final s in sources) if (s.id != song.origin.name) ask(s)];
  final sure = Completer<Track?>();
  for (final search in searches) {
    unawaited(search.then((t) {
      if (t != null && (wanted == null || t.duration != null) && !sure.isCompleted) sure.complete(t);
    }));
  }
  // None with a known length: one without will do, in the sources' order.
  unawaited(Future.wait(searches).then((all) {
    if (!sure.isCompleted) sure.complete(all.whereType<Track>().firstOrNull);
  }));
  return sure.future;
}
