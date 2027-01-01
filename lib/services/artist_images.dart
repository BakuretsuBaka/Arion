import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sources/source.dart' show OnlineSource, httpClient;
import '../sources/youtube_music.dart';
import 'snapshot_writer.dart';
import '../core/names.dart';
import 'artist_names.dart';

/// Artist photos from YouTube Music, or Deezer when that has none, saved to disk so they still show offline.
///
/// [pathFor] answers from the disk cache right away and looks up missing
/// photos in the background (a few at a time); listeners are notified as they
/// arrive. Artists without a photo are remembered for a week.
class ArtistImageService extends ChangeNotifier {
  /// [lookups] are asked in turn for a photo's address; the first to have one
  /// wins, so one that is down or has none leaves the next to answer.
  ArtistImageService(this.youtube, {List<Future<String?> Function(String name)>? lookups}) : _lookups = lookups;
  final YouTubeMusicSource youtube;
  final List<Future<String?> Function(String name)>? _lookups;

  /// The online sources to ask for an artist picture last, in order.
  List<OnlineSource> Function() sources = () => const [];

  /// The ids of the sources your songs by an artist come from, the one with
  /// most of them first. Those are asked for the picture before anyone else.
  List<String> Function(String name) yourSources = (_) => const [];

  /// Every source, those switched off included: one you have songs from is
  /// still asked about its own artists.
  List<OnlineSource> Function() allSources = () => const [];

  /// Who to ask for [name]'s picture, in turn: your songs' sources, then
  /// YouTube Music, Deezer, and every other source with an artist search.
  List<Future<String?> Function(String name)> lookupsFor(String name) {
    if (_lookups case final given?) return given;
    final all = {for (final s in allSources()) s.id: s};
    final asked = <String>{};
    return [
      for (final id in yourSources(name))
        if (id == youtube.id && asked.add(id))
          youtube.artistImage
        else if (all[id] case final source? when asked.add(id))
          (String name) => _from([source], name),
      if (!asked.contains(youtube.id)) youtube.artistImage,
      (name) async => await ArtistNames.shared?.picture(name),
      (name) => _from([for (final s in sources()) if (s.id != youtube.id && !asked.contains(s.id)) s], name),
    ];
  }

  /// The picture of an artist with exactly this name, from the first source
  /// (in order) that has one. All are asked at once.
  Future<String?> _from(List<OnlineSource> among, String name) async {
    final key = normalizeName(name);
    Future<String?> ask(OnlineSource source) async {
      final hits = await source.searchArtists(name).timeout(const Duration(seconds: 10));
      for (final hit in hits) {
        final url = hit.artUrl;
        if (url != null && url.startsWith('http') && normalizeName(hit.title) == key) return url;
      }
      return null;
    }

    // Started together so the slowest doesn't hold up the rest.
    final asked = [for (final s in among) ask(s).then<(String?, Object?)>((u) => (u, null), onError: (Object e) => (null, e))];
    Object? failure;
    var answered = 0;
    for (final answer in asked) {
      final (url, error) = await answer;
      if (url != null) return url;
      if (error == null) {
        answered++;
      } else {
        failure ??= error;
      }
    }
    // Some sources are always down or blocked: only when none answered is
    // "no photo" not something to remember.
    if (answered == 0 && failure != null) throw failure;
    return null;
  }

  /// The address of [name]'s photo from the first lookup that has one. Null
  /// when none has; throws when none had one and one failed, so a hiccup
  /// isn't remembered as "no photo".
  @visibleForTesting
  Future<String?> findUrl(String name) async {
    Object? failure;
    for (final lookup in lookupsFor(name)) {
      try {
        final url = await lookup(name);
        if (url != null && url.isNotEmpty) return url;
      } catch (error) {
        failure = error;
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  /// The first picture found that is a real one: a lookup whose address leads
  /// to a stand-in leaves the next to answer. [firstFailed]: the one asked
  /// first didn't answer, so this is another's. Null when none has one; throws
  /// when none had one and one failed.
  Future<({List<int>? photo, bool firstFailed})> _findPhoto(String name) async {
    Object? failure;
    var firstFailed = false;
    final lookups = lookupsFor(name);
    for (final (i, lookup) in lookups.indexed) {
      try {
        final url = await lookup(name);
        if (url == null || url.isEmpty) continue;
        final res = await httpClient.bufferedRequest('GET', Uri.parse(url));
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty && !isStockAvatar(res.bodyBytes)) return (photo: res.bodyBytes, firstFailed: firstFailed);
      } catch (error) {
        failure = error;
        if (i == 0) firstFailed = true;
      }
    }
    if (failure != null) throw failure;
    return (photo: null, firstFailed: false);
  }

  Directory? _dir;
  final Map<String, String> _files = {}; // key -> file name ('' = no photo)
  final Map<String, DateTime> _checked = {};

  /// The source of yours that came first when a photo was looked up.
  final Map<String, String> _via = {};

  /// When a saved photo was last looked up again with nothing to replace it.
  final Map<String, DateTime> _later = {};

  /// Artists whose saved photo was already weighed against that, this run.
  final Set<String> _weighed = {};
  final Set<String> _pending = {};

  /// When a lookup failed: it isn't repeated each time the artist is shown.
  final Map<String, DateTime> _failedAt = {};
  static const _askAgainAfter = Duration(minutes: 10);
  final _queue = Queue<String>();
  int _running = 0;
  Timer? _saveTimer;
  final _writer = SnapshotWriter();
  bool _ready = false;
  bool _disposed = false;

  static String _key(String name) => normalizeName(name);

  File get _index => File(p.join(_dir!.path, 'index.json'));

  /// [directory] is where the photos are kept (the app's own folder by default).
  Future<void> load({Directory? directory}) async {
    try {
      final dir = directory ?? Directory(p.join((await getApplicationSupportDirectory()).path, 'artist_images'));
      await dir.create(recursive: true);
      _dir = dir;
    } catch (_) {
      return;
    }
    Object? weeded;
    try {
      final j = await readJsonMap(_index);
      weeded = j['weeded'];
      (j['files'] as Map).forEach((k, v) => _files['$k'] = '$v');
      (j['checked'] as Map).forEach((k, v) => _checked['$k'] = DateTime.fromMillisecondsSinceEpoch(v as int));
      (j['via'] as Map?)?.forEach((k, v) => _via['$k'] = '$v');
      (j['later'] as Map?)?.forEach((k, v) => _later['$k'] = DateTime.fromMillisecondsSinceEpoch(v as int));
    } catch (_) {
      // First run.
    }
    await _dropStockAvatars(weeded: weeded == _stockAvatars.length);
    if (_disposed) return;
    _ready = true;
    notifyListeners();
    _pump();
  }

  /// SHA-256 of the grey "artist avatar" YouTube Music used to send for an
  /// artist without a photo (two sizes of it).
  static const _stockAvatars = {
    'e6599e5db7546d21fc3031d6388c0a6932850b595c1727cdee17272d91ad3d3a',
    'de9241c388efb4def8750145a1ebbdaa9ee41e179acdd7b2cf1bdfb0941c1e25',
    // JioSaavn's logo, which its artist pages send for artists without a photo.
    '83210a73c4590ff676af822393c7a6ce8ee8614353c18a630b5bb23f096913b1',
    // Deezer's grey silhouette, in the sizes it sends (1000, 500, 250, 120, 56 pixels).
    // Its search lists an address for such artists, which redirects to it.
    'bd8dae144dc585a7eb090e2071fe386bbe0df6ebcc47ee0d96d5ec5c23274530',
    '788f1c0dfecd70cff718aa3056fa41efa140b82d81d2dd83bdd4df4b97354165',
    '0b38774db81d149453e75090a4602c520978314a2db3fc9b190df35cd58c4203',
    '21b1597205377273bb41cfc878c0bb60e26d766ae93d302ebab322209f7c4c1e',
    '45783de2828b2c9d870849dc03eb00393e2458acea79a81b0b8e6843378a2c5f',
  };

  /// Whether [bytes] are one of those stand-ins, and no picture of the artist.
  @visibleForTesting
  static bool isStockAvatar(List<int> bytes) => bytes.length <= 100 * 1024 && _stockAvatars.contains(sha256.convert(bytes).toString());

  /// Photos saved before that was refused: forgotten, so the artist is
  /// looked up again (and shows a cover of theirs meanwhile).
  /// [weeded]: all were read for it at an earlier start.
  Future<void> _dropStockAvatars({required bool weeded}) async {
    var dropped = !weeded && _files.values.any((file) => file.isNotEmpty);
    for (final key in [for (final e in _files.entries) if (e.value.isNotEmpty) e.key]) {
      try {
        final file = File(p.join(_dir!.path, _files[key]!));
        // Gone from the disk: looked up again.
        if (!await file.exists()) {
          _files.remove(key);
          _checked.remove(key);
          dropped = true;
          continue;
        }
        if (weeded || await file.length() > 100 * 1024) continue;
        if (!isStockAvatar(await file.readAsBytes())) continue;
        await file.delete();
        _files.remove(key);
        _checked.remove(key);
        dropped = true;
      } catch (_) {
        // Not readable: left as it is.
      }
    }
    if (dropped) _saveTimer ??= Timer(const Duration(milliseconds: 350), _save);
  }

  /// Whether missing photos are looked up online (a setting); saved ones show either way.
  bool lookupsEnabled = true;

  bool _offline = false;
  bool get offline => _offline;
  set offline(bool value) {
    if (_offline == value) return;
    _offline = value;
    if (!value) {
      _failedAt.clear();
      _pump();
    }
  }

  /// The cached photo for [name], or null (a lookup starts if there is none yet).

  String? cachedPathFor(String name) {
    final file = _files[_key(name)];
    return _dir == null || file == null || file.isEmpty ? null : p.join(_dir!.path, file);
  }

  String? pathFor(String name) {
    if (_disposed || name.isEmpty || name == 'Unknown artist') return null;
    final key = _key(name);
    final cached = cachedPathFor(name);
    if (cached != null) {
      _weigh(name, key);
      return cached;
    }
    final checked = _checked[key];
    final fresh = checked != null && DateTime.now().difference(checked) < const Duration(days: 7);
    final failed = _failedAt[key];
    if (failed != null && DateTime.now().difference(failed) < _askAgainAfter) return null;
    if (lookupsEnabled && !offline && !fresh && _pending.add(key)) {
      _queue.add(name);
      _pump();
    }
    return null;
  }

  /// The source of yours whose picture of [name] should be taken first.
  String? _preferred(String name) {
    final asked = {youtube.id, for (final s in allSources()) s.id};
    return yourSources(name).where(asked.contains).firstOrNull;
  }

  /// A saved photo found before this source of yours came first is looked up
  /// again. It stays until there is another.
  void _weigh(String name, String key) {
    if (!_ready || !lookupsEnabled || offline || !_weighed.add(key)) return;
    final first = _preferred(name);
    final later = _later[key];
    if (first == null || _via[key] == first || later != null && DateTime.now().difference(later) < const Duration(days: 7) || !_pending.add(key)) return;
    _queue.add(name);
    // After the frame: [pathFor] is called while widgets build.
    scheduleMicrotask(_pump);
  }

  void _pump() {
    while (!_disposed && _ready && !offline && _running < 3 && _queue.isNotEmpty) {
      final name = _queue.removeFirst();
      _running++;
      _fetch(name).whenComplete(() {
        _running--;
        _pump();
      });
    }
  }

  Future<void> _fetch(String name) async {
    final key = _key(name);
    try {
      final old = _files[key] ?? '';
      final checked = _checked[key];
      if (old.isEmpty && checked != null && DateTime.now().difference(checked) < const Duration(days: 7)) return;
      final first = _preferred(name);
      final (:photo, :firstFailed) = await _findPhoto(name);
      var file = old;
      if (offline) return;
      if (old.isNotEmpty) {
        // Another source's picture doesn't replace the saved one while the
        // one that counts is down: asked again next time.
        if (firstFailed) return;
        if (photo == null) {
          _later[key] = DateTime.now();
          if (!_disposed) _saveTimer ??= Timer(const Duration(milliseconds: 350), _save);
          return;
        }
      }
      if (photo != null) {
        // A new name for another picture: images are cached by their path.
        final picture = sha256.convert(photo).toString().substring(0, 8);
        file = '${sha256.convert(utf8.encode(key))}-$picture.jpg';
        await File(p.join(_dir!.path, file)).writeAsBytes(photo);
        if (old.isNotEmpty && old != file) {
          await File(p.join(_dir!.path, old)).delete().then<void>((_) {}, onError: (Object _) {});
        }
      }
      _files[key] = file;
      _checked[key] = DateTime.now();
      if (first != null && photo != null && !firstFailed) _via[key] = first;
      if (_disposed) return;
      _saveTimer ??= Timer(const Duration(milliseconds: 350), _save);
      if (file != old) notifyListeners();
    } catch (_) {
      // Offline or blocked: tried again later.
      if (!offline) _failedAt[key] = DateTime.now();
    } finally {
      _pending.remove(key);
    }
  }

  void _save() {
    _saveTimer = null;
    _writer.saveJson(_index, {
      'weeded': _stockAvatars.length,
      'files': Map.of(_files),
      'via': Map.of(_via),
      'later': {for (final e in _later.entries) e.key: e.value.millisecondsSinceEpoch},
      'checked': {for (final e in _checked.entries) e.key: e.value.millisecondsSinceEpoch},
    }, background: _files.length > 200);
  }

  /// Writes a pending index save now (before quitting).
  Future<void> flush() async {
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _save();
    }
    await _writer.idle;
  }

  @override
  void dispose() {
    _disposed = true;
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _save();
    }
    super.dispose();
  }
}
