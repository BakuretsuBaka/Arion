import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/track.dart';
import 'folder_size.dart';

class LyricLine {
  const LyricLine(this.time, this.text);
  final Duration time;
  final String text;
}

class Lyrics {
  const Lyrics({this.synced, this.plain, this.instrumental = false});
  final List<LyricLine>? synced;
  final String? plain;
  final bool instrumental;

  bool get isEmpty => (synced == null || synced!.isEmpty) && (plain == null || plain!.trim().isEmpty) && !instrumental;

  /// Index of the line being sung at [position] (-1 before the first one).
  int lineAt(Duration position) {
    final lines = synced;
    if (lines == null || lines.isEmpty) return -1;
    // Highlight a touch early, like Spotify, so the line lights up as it starts.
    final t = position + const Duration(milliseconds: 250);
    var lo = 0, hi = lines.length - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (lines[mid].time <= t) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return found;
  }

  /// Parses LRC text ("[01:23.45] line"). Lines may carry several timestamps;
  /// tags like [ar:…] are ignored.
  static List<LyricLine> parseLrc(String lrc) {
    final out = <LyricLine>[];
    final stamp = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
    for (final raw in const LineSplitter().convert(lrc)) {
      final stamps = stamp.allMatches(raw).toList();
      if (stamps.isEmpty) continue;
      final text = raw.substring(stamps.last.end).trim();
      for (final m in stamps) {
        final frac = m.group(3) ?? '0';
        final ms = int.parse(frac.padRight(3, '0').substring(0, 3));
        out.add(LyricLine(
          Duration(minutes: int.parse(m.group(1)!), seconds: int.parse(m.group(2)!), milliseconds: ms),
          text,
        ));
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

}

/// Lyrics from LRCLIB (lrclib.net): free, no account, synced lyrics for a
/// large catalogue. Fetched when a song starts and kept on disk, so they also
/// show for downloaded songs offline.
class LyricsService extends ChangeNotifier {
  LyricsService({http.Client? client, Future<Directory> Function()? dir})
      : _client = client ?? http.Client(),
        _dir = dir ?? getApplicationSupportDirectory;

  final http.Client _client;
  final Future<Directory> Function() _dir;
  static const _api = 'https://lrclib.net/api';
  // LRCLIB asks apps to say who they are.
  static const _headers = {'User-Agent': 'Arion (https://github.com/BakuretsuBaka/Arion)'};
  static const _retryMissingAfter = Duration(days: 7);

  bool enabled = true;
  final Map<String, Lyrics?> _memory = {};
  final Map<String, DateTime> _missingSince = {};
  final Map<String, Future<Lyrics?>> _inFlight = {};

  /// Already-known lyrics for [t] (null = unknown or none).
  bool _offline = false;
  final _offlineMissing = <String>{};

  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (!value) _offlineMissing.clear();
    notifyListeners();
  }

  bool get offline => _offline;

  Lyrics? cached(Track t) => _memory[t.id];

  /// Remembers [lyrics] for [id]; only the most recent songs stay in memory
  /// (the rest are on disk).
  Lyrics? _keep(String id, Lyrics? lyrics) {
    _memory.remove(id);
    _memory[id] = lyrics;
    if (lyrics == null) {
      _missingSince[id] = DateTime.now();
    } else {
      _missingSince.remove(id);
    }
    if (_memory.length > 200) _missingSince.remove(_memory.keys.first);
    if (_memory.length > 200) _memory.remove(_memory.keys.first);
    return lyrics;
  }
  bool isLoading(Track t) => _inFlight.containsKey(t.id);
  bool knownMissing(Track t) =>
      (_memory.containsKey(t.id) && _memory[t.id] == null) || _offlineMissing.contains(t.id);

  Future<Directory> _folder() async {
    final d = Directory(p.join((await _dir()).path, 'lyrics'));
    await d.create(recursive: true);
    return d;
  }

  static String _fileName(String id) => '${sha256.convert(utf8.encode(id))}.json';
  static String _legacyFileName(String id) => '${id.hashCode.toUnsigned(32).toRadixString(16)}-${id.length}.json';

  /// Asks again for a song that had no lyrics. Lyrics already found are
  /// kept, so reloading offline can't lose them.
  Future<void> retry(Track t) async {
    if (_memory[t.id] != null) return;
    _memory.remove(t.id);
    _offlineMissing.remove(t.id);
    final folder = await _folder();
    for (final name in [_fileName(t.id), _legacyFileName(t.id)]) {
      final file = File(p.join(folder.path, name));
      try {
        // Only a remembered "none": saved lyrics may just not be loaded yet.
        if (await file.exists() && (jsonDecode(await file.readAsString()) as Map)['none'] == true) await file.delete();
      } catch (e) {
        debugPrint('Could not read saved lyrics: $e');
      }
    }
    notifyListeners();
  }

  Future<Lyrics?> get(Track t) {
    if (!enabled || _offlineMissing.contains(t.id)) return Future.value(null);
    // A "none" is asked again after a week, also in an app that stays open.
    final since = _missingSince[t.id];
    if (since != null && DateTime.now().difference(since) >= _retryMissingAfter) {
      _memory.remove(t.id);
      _missingSince.remove(t.id);
    }
    if (_memory.containsKey(t.id)) return Future.value(_memory[t.id]);
    return _inFlight[t.id] ??= _load(t).whenComplete(() {
      _inFlight.remove(t.id);
      notifyListeners();
    });
  }

  Future<Lyrics?> _load(Track t) async {
    final folder = await _folder();
    // After the first await: get() is often called while a screen is being built.
    notifyListeners();
    final file = File(p.join(folder.path, _fileName(t.id)));
    // Disk first.
    try {
      final saved = await file.exists() ? file : File(p.join(folder.path, _legacyFileName(t.id)));
      if (await saved.exists()) {
        final contents = await saved.readAsString();
        final j = jsonDecode(contents) as Map<String, dynamic>;
        if (saved.path != file.path) {
          await file.writeAsString(contents);
          await saved.delete();
        }
        final none = j['none'] == true;
        final at = DateTime.tryParse('${j['at']}') ?? DateTime(2000);
        if (!none) return _keep(t.id, _fromJson(j));
        if (DateTime.now().difference(at) < _retryMissingAfter) return _keep(t.id, null);
      }
    } catch (e) {
      debugPrint('Could not read saved lyrics: $e');
    }

    if (offline) {
      _offlineMissing.add(t.id);
      return null;
    }
    try {
      final hit = await _fetch(t);
      final lyrics = hit == null ? null : _fromJson(hit);
      final result = (lyrics == null || lyrics.isEmpty) ? null : lyrics;
      _keep(t.id, result);
      await file.writeAsString(jsonEncode(result == null
          ? {'none': true, 'at': DateTime.now().toIso8601String()}
          : {'lrc': hit!['syncedLyrics'], 'plain': hit['plainLyrics'], 'instrumental': hit['instrumental'] == true}));
      return result;
    } catch (_) {
      // Offline or LRCLIB down: try again next time, don't remember "none".
      return null;
    }
  }

  Lyrics _fromJson(Map<String, dynamic> j) {
    final lrc = (j['lrc'] ?? j['syncedLyrics']) as String?;
    final synced = lrc == null || lrc.trim().isEmpty ? null : Lyrics.parseLrc(lrc);
    return Lyrics(
      synced: synced == null || synced.isEmpty ? null : synced,
      plain: (j['plain'] ?? j['plainLyrics']) as String?,
      instrumental: j['instrumental'] == true,
    );
  }

  /// Title without "(feat. …)", "- 2011 Remaster" and similar, for matching.
  static String cleanTitle(String s) => s
      .replaceAll(RegExp(r'\s*[\(\[](feat|ft|with|prod)\.?[^\)\]]*[\)\]]', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s+-\s+.*(remaster|version|edit|mix|live|mono|stereo).*$', caseSensitive: false), '')
      .replaceAll(RegExp(r'\s*[\(\[][^\)\]]*(remaster|version|edit|live|mono|stereo)[^\)\]]*[\)\]]', caseSensitive: false), '')
      .trim();

  /// The artist to look for: the first one credited, but "Simon & Garfunkel" or
  /// "Earth, Wind & Fire" are one.
  static String _firstArtist(String s) => Track.primaryArtist(s);

  Future<Map<String, dynamic>?> _fetch(Track t) async {
    final title = cleanTitle(t.title);
    final artist = _firstArtist(t.artist);
    if (title.isEmpty || artist.isEmpty || artist == 'Unknown artist') return null;
    final secs = t.duration?.inSeconds;

    // 1. Exact lookup (needs the length within ~2 s of LRCLIB's entry).
    if (secs != null && secs > 0) {
      final r = await _client
          .get(Uri.parse('$_api/get').replace(queryParameters: {
            'track_name': title,
            'artist_name': artist,
            if (t.album.isNotEmpty && t.album != 'Unknown album') 'album_name': t.album,
            'duration': '$secs',
          }), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (r.statusCode == 200) return jsonDecode(r.body) as Map<String, dynamic>;
      if (r.statusCode != 404) throw HttpException('LRCLIB returned HTTP ${r.statusCode}');
    }

    // 2. Search, preferring synced lyrics of about the same length.
    final r = await _client
        .get(Uri.parse('$_api/search').replace(queryParameters: {'track_name': title, 'artist_name': artist}),
            headers: _headers)
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw HttpException('LRCLIB returned HTTP ${r.statusCode}');
    final hits = (jsonDecode(r.body) as List).cast<Map<String, dynamic>>();
    return pickBest(hits, title: title, seconds: secs);
  }

  @visibleForTesting
  static Map<String, dynamic>? pickBest(List<Map<String, dynamic>> hits, {required String title, int? seconds}) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    final want = norm(title);
    int score(Map<String, dynamic> h) {
      var s = 0;
      if (norm(cleanTitle('${h['trackName'] ?? ''}')) == want) s += 4;
      if ((h['syncedLyrics'] as String?)?.isNotEmpty ?? false) s += 2;
      final d = (h['duration'] as num?)?.toDouble();
      if (seconds != null && d != null) {
        final off = (d - seconds).abs();
        if (off <= 3) {
          s += 3;
        } else if (off > 15) {
          s -= 5; // different version of the song: its timings would be wrong
        }
      }
      return s;
    }

    Map<String, dynamic>? best;
    var bestScore = 3; // needs at least a title match or a close length + lyrics
    for (final h in hits) {
      final sc = score(h);
      if (sc > bestScore) {
        best = h;
        bestScore = sc;
      }
    }
    return best;
  }

  /// Removes cached lyrics; returns the bytes freed.
  Future<int> clearCache() async {
    _memory.clear();
    _offlineMissing.clear();
    final freed = await clearFolder(await _folder());
    notifyListeners();
    return freed;
  }

  Future<int> cacheSize() async {
    return folderSize(await _folder());
  }
}
