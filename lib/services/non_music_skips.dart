import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../core/track.dart';
import '../sources/source.dart';
import 'snapshot_writer.dart';

/// A stretch of a song to jump over.
class SkipSegment {
  const SkipSegment(this.start, this.end);
  final Duration start;
  final Duration end;
}

/// What SponsorBlock's users say about a music video: the parts that aren't
/// the song (talking, skits, long intros). Asked with the first characters of
/// a hash of the video's id, so the service doesn't learn which video it is.
/// SponsorBlock's data is © its contributors, CC BY-NC-SA 4.0.
class NonMusicSkips {
  NonMusicSkips(this._file, {Future<String?> Function(Uri)? get, DateTime Function()? now})
      : _get = get ?? _fetch,
        _now = now ?? DateTime.now;

  final File _file;
  final Future<String?> Function(Uri) _get;
  final DateTime Function() _now;
  final _writer = SnapshotWriter();
  final _asking = <String, Future<List<RawSegment>>>{};

  /// Also skip segments nobody has voted on yet (and no moderator locked).
  bool unrated = false;

  /// Answers kept per video: [at] is when it was asked.
  final _kept = <String, ({int at, List<RawSegment> segments})>{};

  static const _category = 'music_offtopic';
  static const keepFor = Duration(days: 3);

  /// Answers older than [keepFor] stand in while the service is down, but not
  /// for ever, and not without number.
  static const forgetAfter = Duration(days: 30);
  static const mostKept = 1000;

  void _forgetOld() {
    final oldest = _now().subtract(forgetAfter).millisecondsSinceEpoch;
    _kept.removeWhere((_, kept) => kept.at < oldest);
    if (_kept.length <= mostKept) return;
    final byAge = _kept.keys.toList()..sort((a, b) => _kept[a]!.at.compareTo(_kept[b]!.at));
    byAge.take(_kept.length - mostKept).forEach(_kept.remove);
  }

  @visibleForTesting
  int get kept => _kept.length;
  static final _videoId = RegExp(r'^yt:([A-Za-z0-9_-]{11})$');

  /// Longest a song may differ from the video the segments were made for.
  static const maxLengthDifference = Duration(milliseconds: 2500);

  static Future<String?> _fetch(Uri uri) async {
    final r = await httpClient
        .get(uri, headers: {'user-agent': 'Arion (https://github.com/BakuretsuBaka/Arion)'})
        .timeout(const Duration(seconds: 10));
    if (r.statusCode == 404) return '[]';
    return r.statusCode == 200 ? r.body : null;
  }

  Future<void> load() async {
    try {
      for (final MapEntry(:key, :value) in (await readJsonMap(_file)).entries) {
        if (value is! Map || value['at'] is! int || value['s'] is! List) continue;
        _kept[key] = (
          at: value['at'] as int,
          segments: [
            for (final s in value['s'] as List)
              if (s is List && s.length == 5) RawSegment(_d(s[0]), _d(s[1]), s[2] is int ? s[2] as int : 0, s[3] == 1, _d(s[4])),
          ],
        );
      }
    } catch (_) {
      // Asked again when needed.
    }
    _forgetOld();
  }

  static double _d(Object? v) => v is num ? v.toDouble() : 0;

  /// The parts to jump over in [t]; none for anything that isn't a YouTube
  /// video, or when the service can't be reached.
  Future<List<SkipSegment>> segments(Track t) async {
    final id = _videoId.firstMatch(t.id)?.group(1);
    if (id == null) return const [];
    final raw = await (_asking[id] ??= _ask(id).whenComplete(() {
      _asking.remove(id);
    }));
    return choose(raw, unrated: unrated, length: t.duration);
  }

  /// [segments] without waiting; null when they haven't been asked for yet.
  List<SkipSegment>? known(Track t) {
    final kept = _kept[_videoId.firstMatch(t.id)?.group(1)];
    return kept == null ? null : choose(kept.segments, unrated: unrated, length: t.duration);
  }

  Future<List<RawSegment>> _ask(String id) async {
    final kept = _kept[id];
    if (kept != null && _now().millisecondsSinceEpoch - kept.at < keepFor.inMilliseconds) return kept.segments;
    try {
      final prefix = sha256.convert(utf8.encode(id)).toString().substring(0, 5);
      final body = await _get(Uri.https('sponsor.ajay.app', '/api/skipSegments/$prefix', {
        'categories': '["$_category"]',
        'actionTypes': '["skip"]',
      }));
      if (body == null) return kept?.segments ?? const [];
      final found = parse(body, id);
      _kept[id] = (at: _now().millisecondsSinceEpoch, segments: found);
      _forgetOld();
      unawaited(_writer.saveLatestJson(_file, {
        for (final e in _kept.entries)
          e.key: {
            'at': e.value.at,
            's': [for (final s in e.value.segments) [s.start, s.end, s.votes, s.locked ? 1 : 0, s.videoLength]],
          },
      }));
      return found;
    } catch (_) {
      return kept?.segments ?? const [];
    }
  }

  /// The segments of [videoId] in the service's answer.
  static List<RawSegment> parse(String body, String videoId) {
    final out = <RawSegment>[];
    final j = jsonDecode(body);
    if (j is! List) return out;
    for (final entry in j.whereType<Map>()) {
      if (entry['videoID'] != videoId || entry['segments'] is! List) continue;
      for (final s in (entry['segments'] as List).whereType<Map>()) {
        final span = s['segment'];
        if (s['category'] != _category || s['actionType'] != 'skip' || span is! List || span.length != 2) continue;
        final a = _d(span[0]), b = _d(span[1]);
        if (a < 0 || b - a < 1) continue;
        out.add(RawSegment(a, b, s['votes'] is int ? s['votes'] as int : 0, s['locked'] == 1, _d(s['videoDuration'])));
      }
    }
    return out;
  }

  /// Which segments to jump over: those a moderator locked or people voted up,
  /// and with [unrated] those nobody voted on; never a downvoted one. None if
  /// the song is not as long as the video they were made for.
  static List<SkipSegment> choose(List<RawSegment> raw, {required bool unrated, Duration? length}) {
    final out = <SkipSegment>[];
    for (final s in raw) {
      if (s.votes < 0) continue;
      if (!(s.locked || s.votes >= 1 || unrated)) continue;
      if (s.videoLength > 0 && length != null) {
        if ((Duration(milliseconds: (s.videoLength * 1000).round()) - length).abs() > maxLengthDifference) continue;
      }
      out.add(SkipSegment(Duration(milliseconds: (s.start * 1000).round()), Duration(milliseconds: (s.end * 1000).round())));
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  Future<void> get idle => _writer.idle;
}

/// A segment as the service gave it.
class RawSegment {
  const RawSegment(this.start, this.end, this.votes, this.locked, this.videoLength);
  final double start;
  final double end;
  final int votes;
  final bool locked;

  /// The video's length, in seconds, when the segment was made; 0 if unknown.
  final double videoLength;
}

