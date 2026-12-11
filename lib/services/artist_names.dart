import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/track.dart';
import '../sources/source.dart';
import 'snapshot_writer.dart';

/// Whether "A & B", "A, B" or "A x B" is two artists or one act with such a name.
/// Looked up in Deezer's catalog as soon as a credit is on screen, and
/// remembered.
class ArtistNames extends ChangeNotifier {
  ArtistNames(this._file, {Future<String> Function(Uri)? get, this.spacing = const Duration(milliseconds: 500)}) : _get = get ?? getText;

  /// Set once the app has started; null in tests, which then ask nothing.
  static ArtistNames? shared;

  final File _file;
  final Future<String> Function(Uri) _get;
  final Duration spacing;
  final _writer = SnapshotWriter();

  /// Lowercase name → whether it is one artist.
  final _answers = <String, bool>{};
  final _asked = <String>{};
  Future<void> _queue = Future.value();

  Future<void> load() async {
    try {
      for (final MapEntry(:key, :value) in (await readJsonMap(_file)).entries) {
        if (value is! bool) continue;
        _answers[key] = value;
        if (value) Track.wholeArtistNames.add(key);
      }
      notifyListeners();
    } catch (_) {
      // Asked again when needed.
    }
  }

  static final _between = RegExp(r'\s*,\s*|\s+&\s+|\s+[xX×]\s+(?!&|,|feat\b|ft\b)');
  static final _guests = RegExp(r'\s+(?:feat|ft|featuring)\.?\s+', caseSensitive: false);

  /// The stretches of [credit] that could be one artist's name.
  static Iterable<String> candidates(String credit) sync* {
    for (final part in credit.split(_guests)) {
      final joins = _between.allMatches(part).toList();
      // A long list of names is a list.
      if (joins.isEmpty || joins.length > 3) continue;
      final starts = [0, for (final j in joins) j.end];
      final ends = [for (final j in joins) j.start, part.length];
      for (var i = 0; i < starts.length; i++) {
        for (var k = i + 1; k < ends.length; k++) {
          yield part.substring(starts[i], ends[k]).trim();
        }
      }
    }
  }

  void check(String credit) {
    for (final name in candidates(credit)) {
      final key = name.toLowerCase();
      if (key.isEmpty || _answers.containsKey(key)) continue;
      // A source said so: no need to ask, but keep it for next time.
      if (Track.wholeArtistNames.contains(key)) {
        _answers[key] = true;
        unawaited(_writer.saveLatestJson(_file, {..._answers}));
        continue;
      }
      if (!_asked.add(key)) continue;
      // One at a time, so a long list doesn't flood the catalog.
      _queue = _queue.then((_) => _ask(name, key));
    }
  }

  static String _plain(String s) => s.toLowerCase().replaceAll(' and ', ' & ').replaceAll(RegExp(r'\s+'), ' ').trim();

  Future<void> _ask(String name, String key) async {
    try {
      final body = jsonDecode(await _get(Uri.https('api.deezer.com', '/search/artist', {'q': name, 'limit': '10'}))) as Map;
      final data = body['data'];
      // An error answer (asked too often) says nothing about the name.
      if (data is! List) return;
      // People list pairings as artists too: those have no albums of their
      // own, or hardly anyone following them.
      final one = data.whereType<Map>().any((a) =>
          _plain('${a['name']}') == _plain(name) && ((a['nb_fan'] as int?) ?? 0) >= 1000 && ((a['nb_album'] as int?) ?? 0) > 0);
      _answers[key] = one;
      unawaited(_writer.saveLatestJson(_file, {..._answers}));
      if (one) {
        Track.wholeArtistNames.add(key);
        notifyListeners();
      }
    } catch (_) {
      // Offline: asked again next time Arion runs.
    }
    await Future<void>.delayed(spacing);
  }

  /// Done asking and saving.
  Future<void> get idle async {
    await _queue;
    await _writer.idle;
  }
}
