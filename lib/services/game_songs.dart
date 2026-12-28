import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/errors.dart';
import '../core/game_soundtrack.dart';
import '../core/request_cancellation.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../sources/source.dart' show httpClient;
import 'search_ranking.dart';

/// Song titles of game soundtracks, for the two sources whose own search only
/// knows albums. Everything here is searched on this device.

/// The most songs one search gives.
const _most = 40;

final _separators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// The words of [query], longest first: the rarest is most likely the longest.
List<String> _wordsOf(String query) =>
    ({for (final w in query.toLowerCase().split(_separators)) if (w.isNotEmpty) w}.toList())
      ..sort((a, b) => b.length - a.length);

/// Whether every one of [words] is in the song's or album's name, and at least
/// one in the song's.
bool _named(List<String> words, String title, String album) {
  final song = title.toLowerCase(), game = album.toLowerCase();
  return words.any(song.contains) && words.every((w) => song.contains(w) || game.contains(w));
}

/// Albums Arion has read, so their songs can be found by title. One small file
/// for each, the ones not read for the longest time making room for new ones.
class ReadGames {
  ReadGames(this.folder, {this.keep = 400});

  final Directory folder;
  final int keep;
  Future<void> _last = Future.value();

  Future<T> _inTurn<T>(Future<T> Function() work) {
    final done = _last.then((_) => work());
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Remembers the [songs] of the album at [url].
  Future<void> note(String url, List<Track> songs) {
    if (songs.isEmpty) return Future.value();
    // A rip of nothing but sounds can have thousands.
    final json = [for (final t in songs.take(1000)) t.toPortableJson()];
    final path = p.join(folder.path, '${songs.first.origin.name}-${sha1.convert(utf8.encode(url))}.json');
    return _inTurn(() async {
      try {
        await folder.create(recursive: true);
        await _write(path, json, keep);
      } catch (e) {
        logError('Could not remember a game’s songs', e);
      }
    });
  }

  // The work for another isolate stands in functions of its own: a closure in a
  // method would take this whole object along, which can't be sent.
  static Future<void> _write(String path, Object json, int keep) => Isolate.run(() {
    File('$path.tmp')
      ..writeAsStringSync(jsonEncode(json))
      ..renameSync(path);
    final files = _files(p.dirname(path));
    if (files.length <= keep) return;
    final age = {for (final f in files) f.path: f.lastModifiedSync()};
    files.sort((a, b) => age[a.path]!.compareTo(age[b.path]!));
    for (final f in files.take(files.length - keep)) {
      f.deleteSync();
    }
  });

  static Future<List<Track>> _read(String folder, String origin, String query) => Isolate.run(() {
    final words = _wordsOf(query);
    final found = <Track>[];
    for (final file in _files(folder)) {
      if (!p.basename(file.path).startsWith('$origin-')) continue;
      try {
        for (final song in (jsonDecode(file.readAsStringSync()) as List).cast<Map<String, dynamic>>()) {
          if (_named(words, '${song['title']}', '${song['album']}')) found.add(Track.fromJson(song));
        }
      } catch (_) {
        // A file cut short: the album is noted again when it is next opened.
      }
    }
    return rank(query, found, (t) => (t.title, t.album)).take(_most).toList();
  });

  static List<File> _files(String folder) => [
    for (final f in Directory(folder).listSync(followLinks: false))
      if (f is File && f.path.endsWith('.json')) f,
  ];

  /// The songs of [origin]'s albums that answer to [query], best first.
  Future<List<Track>> search(TrackOrigin origin, String query) {
    if (_wordsOf(query).isEmpty || query.trim().length < 2) return Future.value(const []);
    return _inTurn(() async => await folder.exists() ? await _read(folder.path, origin.name, query) : const []);
  }

  Future<void> clear() => _inTurn(() async {
    if (await folder.exists()) await folder.delete(recursive: true);
  });
}

/// A song of the downloaded list. The list has no address for it, only its
/// place in the album.
typedef ListedSong = ({String slug, int disc, int number, String title, String album, int? year, String? cover, List<String> consoles, String? type, String? publisher});

/// The titles of nearly all songs on KHInsider, downloaded when you ask for it
/// and searched on this device: the site's own search is closed to apps, and
/// its mirror only finds albums. Made daily by github.com/nmt3325/khinsider-index.
class KhinsiderSongs extends ChangeNotifier {
  KhinsiderSongs(this.folder, {Future<http.StreamedResponse> Function(http.BaseRequest)? send, this.allowed})
    : _send = send ?? httpClient.send {
    try {
      final j = jsonDecode(_about.readAsStringSync()) as Map<String, dynamic>;
      if (_list.existsSync()) {
        songs = j['songs'] as int;
        from = DateTime.parse(j['from'] as String);
      }
    } catch (_) {
      // Not downloaded.
    }
  }

  final Directory folder;
  final Future<http.StreamedResponse> Function(http.BaseRequest) _send;

  /// Whether this network may be used ("Download on Wi-Fi only").
  final Future<bool> Function()? allowed;

  static const _releases = 'https://github.com/nmt3325/khinsider-index/releases';

  /// About how much is downloaded, to say so beforehand.
  static const downloadSize = 43 * 1000 * 1000;

  File get _list => File(p.join(folder.path, 'songs.gz'));
  File get _about => File(p.join(folder.path, 'about.json'));

  /// How many songs it lists; null until it is downloaded.
  int? songs;

  /// The day it was made.
  DateTime? from;

  bool get ready => songs != null;

  /// From 0 to 1 while downloading, else null.
  double? progress;
  String? error;
  RequestCancellation? _download;
  Future<void> _last = Future.value();

  /// Reading and replacing the list take turns.
  Future<T> _inTurn<T>(Future<T> Function() work) {
    final done = _last.then((_) => work());
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  void cancel() => _download?.cancel();

  /// Fetches the list, or a newer one.
  Future<void> download() async {
    if (progress != null) return;
    final cancellation = _download = RequestCancellation();
    progress = 0;
    error = null;
    notifyListeners();
    final work = Directory(p.join(folder.path, 'new'));
    try {
      if (!(await allowed?.call() ?? true)) throw Exception(tr('Downloads wait until you’re on Wi-Fi'));
      if (await work.exists()) await work.delete(recursive: true);
      await work.create(recursive: true);
      File file(String name) => File(p.join(work.path, name));
      var got = 0;
      void count(int bytes) {
        got += bytes;
        // The last bit is for sorting it.
        final now = (got / downloadSize * 0.95).clamp(0.0, 0.95);
        if (now - progress! < 0.01) return;
        progress = now;
        notifyListeners();
      }

      await _fetch('$_releases/download/song-index/songs-index.json', file('about'), cancellation, (_) {});
      final about = jsonDecode(await file('about').readAsString()) as Map<String, dynamic>;
      final sum = await _fetch('$_releases/download/song-index/songs.tsv.gz', file('songs'), cancellation, count);
      if (sum != about['sha256']) throw Exception(tr('The list changed while it was downloading. Try again.'));
      await _fetch('$_releases/latest/download/library.json.gz', file('albums'), cancellation, count);
      if (cancellation.isCancelled) return;
      final listed = await _pack(file('songs').path, file('albums').path, file('packed').path);
      if (cancellation.isCancelled) return;
      if (listed == 0) throw Exception(tr('Something went wrong.'));
      final made = DateTime.tryParse('${about['generated']}') ?? DateTime.now();
      await _inTurn(() async {
        // Without its description the list doesn't count, should the app stop here.
        if (await _about.exists()) await _about.delete();
        await file('packed').rename(_list.path);
        await _about.writeAsString(jsonEncode({'songs': listed, 'from': made.toIso8601String()}), flush: true);
      });
      songs = listed;
      from = made;
    } catch (e) {
      if (!cancellation.isCancelled) error = friendlyError(e);
      logError('Could not download KHInsider’s songs', e);
    } finally {
      try {
        if (await work.exists()) await work.delete(recursive: true);
      } on FileSystemException catch (e) {
        logError('Could not tidy up after a download', e);
      }
      progress = null;
      _download = null;
      notifyListeners();
    }
  }

  /// Saves [url] to [to] and returns its SHA-256.
  Future<String> _fetch(String url, File to, RequestCancellation cancellation, void Function(int) count) async {
    final res = await _send(http.AbortableRequest('GET', Uri.parse(url), abortTrigger: cancellation.signal)).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      unawaited(res.stream.drain<void>().catchError((Object _) {}));
      throw Exception('${Uri.parse(url).host} returned HTTP ${res.statusCode}');
    }
    late Digest sum;
    final digest = sha256.startChunkedConversion(ChunkedConversionSink.withCallback((all) => sum = all.single));
    final out = to.openWrite();
    try {
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        if (cancellation.isCancelled) throw http.RequestAbortedException();
        digest.add(chunk);
        out.add(chunk);
        count(chunk.length);
      }
      await out.flush();
    } finally {
      await out.close();
    }
    digest.close();
    return '$sum';
  }

  Future<void> remove() => _inTurn(() async {
    songs = null;
    from = null;
    error = null;
    for (final file in [_about, _list]) {
      if (await file.exists()) await file.delete();
    }
    notifyListeners();
  });

  /// The songs that answer to [query], best first.
  Future<List<Track>> search(String query) {
    // One letter is in nearly every title.
    if (!ready || _wordsOf(query).isEmpty || query.trim().length < 2) return Future.value(const []);
    final path = _list.path;
    return _inTurn(() async {
      if (!ready) return const [];
      return [for (final s in await _find(path, query)) trackOf(s)];
    });
  }

  // Of their own, like ReadGames's.
  static Future<int> _pack(String songs, String albums, String to) => Isolate.run(() => packGameSongs(songs, albums, to));
  static Future<List<ListedSong>> _find(String path, String query) => Isolate.run(() => findGameSongs(path, query));

  @visibleForTesting
  static Track trackOf(ListedSong s) {
    final album = 'https://downloads.khinsider.com/game-soundtracks/album/${s.slug}';
    // Where the song is in the album: KhinsiderSource looks for its page when
    // it is played.
    final place = '$album#${s.disc}-${s.number}-${Uri.encodeComponent(s.title)}';
    final named = s.consoles.join(', ');
    return Track(
      id: 'khinsider:$place',
      title: s.title,
      artist: s.publisher ?? 'Unknown artist',
      album: s.album,
      albumId: album,
      gameRipPlatform: s.type == 'Gamerip' ? khinsiderGamePlatform(s.album, album, platforms: s.consoles) : null,
      consoles: named.isEmpty ? null : named,
      origin: TrackOrigin.khinsider,
      artUrl: s.cover,
      trackNumber: s.number == 0 ? null : s.number,
      discNumber: s.disc == 0 ? null : s.disc,
      year: s.year,
      uri: 'khinsider:$place',
      pageUrl: place,
      downloadExtension: 'mp3',
    );
  }
}

/// Starts an album's line in the packed list; the lines after it are its songs.
const _albumMark = 1;

/// Joins the list of songs with the list of albums into one file, an album's
/// address and name standing once above its songs. Returns how many songs.
@visibleForTesting
Future<int> packGameSongs(String songsPath, String albumsPath, String to) async {
  final albums = <String, String>{};
  try {
    await for (final a in _albums(albumsPath)) {
      final slug = a['slug'];
      if (slug is! String) continue;
      String names(Object? list) => list is List ? list.whereType<String>().join('|') : '';
      final cover = a['cover'];
      albums[slug] = [
        slug,
        a['title'] is String ? a['title'] : _nameOf(slug),
        a['year'] is int ? a['year'] : '',
        cover is String && cover.startsWith('https://') ? cover : '',
        names(a['platforms']),
        a['album_type'] is String ? a['album_type'] : '',
        a['publishers'] is List ? (a['publishers'] as List).whereType<String>().firstOrNull ?? '' : '',
      ].map((x) => '$x'.replaceAll(RegExp(r'[\x00-\x1f]'), ' ')).join('\t');
    }
  } on FormatException catch (e) {
    // The songs are of use without covers too.
    logError('Could not read the list of albums', e);
  }
  final file = File(to).openWrite();
  var count = 0;
  String? album;
  Stream<List<int>> lines() async* {
    final text = StringBuffer();
    await for (final line in File(songsPath).openRead().transform(gzip.decoder).transform(utf8.decoder).transform(const LineSplitter())) {
      final parts = line.split('\t');
      if (parts.length != 4 || parts[3].isEmpty) continue;
      if (parts[0] != album) {
        album = parts[0];
        text.writeCharCode(_albumMark);
        text.write(albums[album] ?? '$album\t${_nameOf(album!)}');
        text.write('\n');
      }
      text.write('${parts[1]}\t${parts[2]}\t${parts[3].replaceAll(String.fromCharCode(_albumMark), ' ')}\n');
      count++;
      if (text.length < 1 << 18) continue;
      yield utf8.encode(text.toString());
      text.clear();
    }
    yield utf8.encode(text.toString());
  }

  await file.addStream(lines().transform(gzip.encoder));
  await file.close();
  return count;
}

/// The albums in a `{…, "albums": [{…}, …]}` file, one at a time: the whole of
/// it at once would take a few hundred megabytes.
Stream<Map<String, dynamic>> _albums(String path) async* {
  const quote = 0x22, backslash = 0x5c, open = 0x7b, close = 0x7d;
  var inside = false, escaped = false, depth = 0;
  final object = BytesBuilder();
  await for (final chunk in File(path).openRead().transform(gzip.decoder)) {
    final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    // Depth 2 is an album; the file itself is depth 1.
    var start = depth >= 2 ? 0 : -1;
    for (var i = 0; i < bytes.length; i++) {
      final b = bytes[i];
      if (inside) {
        if (escaped) {
          escaped = false;
        } else if (b == backslash) {
          escaped = true;
        } else if (b == quote) {
          inside = false;
        }
      } else if (b == quote) {
        inside = true;
      } else if (b == open) {
        if (++depth == 2) start = i;
      } else if (b == close && depth-- == 2) {
        object.add(Uint8List.sublistView(bytes, start, i + 1));
        start = -1;
        yield jsonDecode(utf8.decode(object.takeBytes())) as Map<String, dynamic>;
      }
    }
    if (start >= 0) object.add(Uint8List.fromList(Uint8List.sublistView(bytes, start)));
  }
}

/// "super-mario-64" as a name, for an album the list of albums lacks.
String _nameOf(String slug) {
  var plain = slug;
  try {
    plain = Uri.decodeComponent(slug);
  } catch (_) {
    // Kept as it is.
  }
  return plain.split('-').where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}

/// Searches the packed list at [path]. It is read through as it is, unpacked a
/// piece at a time: its 80 MB pass in well under a second and take no memory.
@visibleForTesting
Future<List<ListedSong>> findGameSongs(String path, String query) async {
  final words = _wordsOf(query);
  final bytes = [for (final w in words) utf8.encode(w)];
  final hits = <ListedSong>[];
  // More than these can only be a word like "track".
  const enough = 60000;
  // Lower and upper case beyond ASCII aren't bytes apart: compared as text.
  final foreign = [for (final w in words) w.codeUnits.any((c) => c >= 0x80)];
  bool holds(Uint8List b, int from, int to, int i) {
    if (!foreign[i]) return _holds(b, from, to, bytes[i]);
    for (var k = from; k < to; k++) {
      if (b[k] >= 0x80) return utf8.decode(Uint8List.sublistView(b, from, to), allowMalformed: true).toLowerCase().contains(words[i]);
    }
    return false;
  }

  var header = Uint8List(0);
  var inAlbum = <bool>[];
  List<String>? album;

  void line(Uint8List b, int from, int to) {
    if (from >= to) return;
    if (b[from] == _albumMark) {
      header = Uint8List.fromList(Uint8List.sublistView(b, from + 1, to));
      inAlbum = [for (var i = 0; i < bytes.length; i++) holds(header, 0, header.length, i)];
      album = null;
      return;
    }
    var any = false;
    for (var i = 0; i < bytes.length; i++) {
      if (holds(b, from, to, i)) {
        any = true;
      } else if (!inAlbum[i]) {
        return;
      }
    }
    if (!any || hits.length >= enough) return;
    final song = utf8.decode(Uint8List.sublistView(b, from, to), allowMalformed: true).split('\t');
    final a = album ??= utf8.decode(header, allowMalformed: true).split('\t');
    if (song.length != 3) return;
    // The address counts as the album's name: it has no accents.
    if (!_named(words, song[2], '${a[1]} ${a[0]}')) return;
    String? field(int i) => a.length > i && a[i].isNotEmpty ? a[i] : null;
    hits.add((
      slug: a[0],
      disc: int.tryParse(song[0]) ?? 0,
      number: int.tryParse(song[1]) ?? 0,
      title: song[2],
      album: a[1],
      year: int.tryParse(field(2) ?? ''),
      // The small copy of the cover, as album pages have it.
      cover: field(3)?.replaceFirstMapped(RegExp(r'/([^/]+)$'), (m) => '/thumbs_large/${m[1]}'),
      consoles: field(4)?.split('|') ?? const [],
      type: field(5),
      publisher: field(6),
    ));
  }

  var rest = Uint8List(0);
  await for (final chunk in File(path).openRead().transform(gzip.decoder)) {
    final b = rest.isEmpty && chunk is Uint8List ? chunk : (Uint8List(rest.length + chunk.length)..setAll(0, rest)..setAll(rest.length, chunk));
    var from = 0;
    for (var i = b.indexOf(10); i >= 0; i = b.indexOf(10, from)) {
      line(b, from, i);
      from = i + 1;
    }
    rest = Uint8List.fromList(Uint8List.sublistView(b, from));
  }
  line(rest, 0, rest.length);

  // The game's own music before covers of it.
  int kind(ListedSong s) => const {'Soundtrack', 'Gamerip'}.contains(s.type) ? 0 : 1;
  hits.sort((a, b) => kind(a) - kind(b));
  return rank(query, hits, (s) => (s.title, s.album)).take(_most).toList();
}

/// Whether [word], in lower case ASCII, is in [b] from [from] to [to].
bool _holds(Uint8List b, int from, int to, List<int> word) {
  final last = to - word.length, first = word[0];
  for (var i = from; i <= last; i++) {
    if (!_same(b[i], first)) continue;
    var j = 1;
    while (j < word.length && _same(b[i + j], word[j])) {
      j++;
    }
    if (j == word.length) return true;
  }
  return false;
}

bool _same(int byte, int lower) => byte == lower || (byte | 0x20) == lower && lower >= 0x61 && lower <= 0x7a;
