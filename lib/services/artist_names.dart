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

  /// Whether names are looked up online at all (a setting), and whether Apple
  /// is asked when Deezer can't answer.
  bool enabled = true;

  /// Lowercase name → whether it is one artist.
  final _answers = <String, bool>{};
  final _asked = <String>{};
  Future<void> _queue = Future.value();

  Future<void> load() async {
    try {
      for (final MapEntry(:key, :value) in (await readJsonMap(_file)).entries) {
        if (value is! bool) continue;
        _answers[key] = value;
        if ((value ? Track.yoursApart : Track.yoursTogether).contains(key)) continue;
        (value ? Track.wholeArtistNames : Track.notWholeArtistNames).add(key);
      }
      notifyListeners();
    } catch (_) {
      // Asked again when needed.
    }
  }

  /// Takes your own corrections and shows them everywhere at once.
  void setYours(List<String> together, List<String> apart) {
    Track.setYourNames(together, apart);
    // What the catalog said counts again for names you took back.
    for (final MapEntry(:key, :value) in _answers.entries) {
      if (!(value ? Track.yoursApart : Track.yoursTogether).contains(key)) {
        (value ? Track.wholeArtistNames : Track.notWholeArtistNames).add(key);
      }
    }
    notifyListeners();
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
    if (!enabled) return;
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

  final _followers = <String, int>{};

  /// The artists Deezer puts next to [name]: names and pictures only.
  Future<List<({String name, String? picture})>> related(String name) async {
    try {
      final hits = (await _search(name)).whereType<Map>();
      // The best known of those with this name.
      final own = hits.where((a) => _plain('${a['name']}') == _plain(name)).toList()
        ..sort((a, b) => ((b['nb_fan'] as num?) ?? 0).compareTo((a['nb_fan'] as num?) ?? 0));
      final id = own.firstOrNull?['id'];
      if (id is! int) return const [];
      final body = jsonDecode(await _get(Uri.https('api.deezer.com', '/artist/$id/related', {'limit': '12'})));
      return [
        for (final a in ((body is Map ? body['data'] : null) as List? ?? const []).whereType<Map>())
          if (a['name'] case final String n when n.isNotEmpty) (name: n, picture: a['picture_big'] as String?),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// How many follow [name] on Deezer; null when it doesn't have them, and
  /// failing when it can't be asked.
  Future<int?> followers(String name) async {
    final key = _plain(name);
    if (_followers[key] case final known?) return known;
    final data = await _search(name);
    // The best known of those with this name.
    int? most;
    for (final a in data.whereType<Map>()) {
      final fans = a['nb_fan'];
      if (_plain('${a['name']}') == key && fans is int && (most == null || fans > most)) most = fans;
    }
    return most == null ? null : _followers[key] = most;
  }

  /// Asked anew next time, for a reload.
  void forgetFollowers(String name) => _followers.remove(_plain(name));

  /// The address of the artist's picture on Deezer; null without one.
  Future<String?> picture(String name) async {
    final key = _plain(name);
    final data = await _search(name);
    Map? best;
    for (final a in data.whereType<Map>()) {
      if (_plain('${a['name']}') != key) continue;
      // Without a photo the address has an empty id: a grey placeholder.
      final url = a['picture_xl'];
      if (url is! String || url.contains('/artist//')) continue;
      if (best == null || ((a['nb_fan'] as int?) ?? 0) > ((best['nb_fan'] as int?) ?? 0)) best = a;
    }
    return best?['picture_xl'] as String?;
  }

  /// Deezer's artists for [name]; fails on an error answer (asked too often),
  /// which says nothing about the name.
  Future<List> _search(String name) async {
    final body = jsonDecode(await _get(Uri.https('api.deezer.com', '/search/artist', {'q': name, 'limit': '10'}))) as Map;
    final data = body['data'];
    return data is List ? data : throw const FormatException('Deezer answered with an error');
  }

  static String _plain(String s) => s.toLowerCase().replaceAll(' and ', ' & ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Whether Apple lists an artist with exactly this name; for when Deezer
  /// can't say. Apple shows no followers, so this only counts a name it has.
  Future<bool?> _appleSays(String name) async {
    try {
      final body = jsonDecode(await _get(Uri.https('itunes.apple.com', '/search', {'term': name, 'entity': 'musicArtist', 'limit': '5'}))) as Map;
      final results = body['results'];
      if (results is! List) return null;
      return results.whereType<Map>().any((a) => _plain('${a['artistName']}') == _plain(name));
    } catch (_) {
      return null;
    }
  }

  Future<void> _ask(String name, String key) async {
    try {
      List? data;
      try {
        data = await _search(name);
      } catch (_) {
        // Deezer is down: Apple may know.
      }
      bool one;
      if (data == null) {
        // An error answer says nothing about the name, so ask Apple, and
        // when it can't say either, ask again another time.
        final apple = await _appleSays(name);
        if (apple == null) {
          _asked.remove(key);
          return;
        }
        one = apple;
      } else {
        // People list pairings as artists too: those have no albums of their
        // own, or hardly anyone following them.
        one = data.whereType<Map>().any((a) =>
            _plain('${a['name']}') == _plain(name) && ((a['nb_fan'] as int?) ?? 0) >= 1000 && ((a['nb_album'] as int?) ?? 0) > 0);
      }
      _answers[key] = one;
      unawaited(_writer.saveLatestJson(_file, {..._answers}));
      if ((one ? Track.yoursApart : Track.yoursTogether).contains(key)) {
        // You said otherwise.
      } else if (one) {
        Track.wholeArtistNames.add(key);
      } else {
        Track.notWholeArtistNames.add(key);
      }
      notifyListeners();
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
