import 'dart:convert';

import '../core/task_slots.dart';
import '../core/track.dart';
import '../sources/source.dart';

/// A release in Deezer's public catalog.
typedef CatalogAlbum = ({int id, String title, String? cover});

/// One song of a release, in its order.
typedef CatalogSong = ({String title, String artist, Duration length});

/// What Mail.ru doesn't send, from Deezer's public catalog: covers, and which
/// songs an album has.
class DeezerCatalog {
  DeezerCatalog({Future<String> Function(Uri)? get}) : _get = get ?? getText, _injected = get != null;

  static final shared = DeezerCatalog();

  final Future<String> Function(Uri) _get;
  final bool _injected;
  final _slots = TaskSlots(4);
  final _found = <String, Future<CatalogAlbum?>>{};

  static String _key(Track t, String title, String artist) =>
      '${artistOf(artist)}|${plain(t.album)}|${plain(title)}|${(t.duration?.inSeconds ?? 0) ~/ 5}';

  static final _guests = RegExp(r'\s*[\(\[]\s*(feat|ft)\b[^\)\]]*[\)\]]|\s+(feat|ft)\.?\s.*$', caseSensitive: false);

  /// Lowercase letters and digits, guests left out. An album called "?" stays
  /// itself.
  static String plain(String s) {
    final name = s.replaceAll(_guests, '').trim().toLowerCase();
    final words = name.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
    return words.isEmpty ? name : words;
  }

  static String artistOf(String s) => plain(Track.primaryArtist(s.replaceAll(_guests, '')));

  static bool sameLength(Duration? a, Duration b) => a == null || b == Duration.zero || (a - b).abs() <= const Duration(seconds: 7);

  /// Too many requests comes as an ordinary answer: a failure, not "nothing".
  static Map _answer(String text) {
    final body = jsonDecode(text) as Map;
    if (body['error'] case {'code': 4}) throw const FormatException('Deezer: quota exceeded');
    return body;
  }

  Future<List<Map>> _data(Uri uri) async {
    final body = _answer(await _get(uri));
    return (body['data'] as List? ?? const []).whereType<Map>().toList();
  }

  /// The release [t] is on: the one named like its album when it names one.
  /// Only an exact artist and title count, so another song's cover never shows.
  Future<CatalogAlbum?> albumOf(Track t) async =>
      await _albumNamed(t, t.rawTitle, t.rawArtist) ?? (t.renamed ? await _albumNamed(t, t.title, t.artist) : null);

  Future<CatalogAlbum?> _albumNamed(Track t, String title, String artist) {
    if (artist == 'Unknown artist' || (!_injected && httpClient.offline)) return Future.value(null);
    final key = _key(t, title, artist);
    final known = _found[key];
    if (known != null) return known;
    if (_found.length >= 500) _found.remove(_found.keys.first);
    return _found[key] = _slots.run(() async {
      try {
        final term = '${Track.primaryArtist(artist)} ${title.replaceAll(_guests, '')}';
        final named = [
          for (final r in await _data(Uri.https('api.deezer.com', '/search', {'q': term, 'limit': '25'})))
            if (plain('${r['title']}') == plain(title) && artistOf('${(r['artist'] as Map?)?['name']}') == artistOf(artist) && r['album'] is Map) r,
        ];
        // The same length first; uploads are often cut or padded, so
        // artist and title are enough when no length fits.
        final close = named.where((r) => sameLength(t.duration, Duration(seconds: r['duration'] as int? ?? 0))).toList();
        final hits = [for (final r in close.isEmpty ? named : close) r['album'] as Map];
        final album = hits.where((a) => plain('${a['title']}') == plain(t.album)).firstOrNull ?? hits.firstOrNull;
        final id = album?['id'];
        if (album == null || id is! int) return null;
        final cover = album['cover_xl'] ?? album['cover_big'];
        final url = cover is String && cover.startsWith('https://') ? cover : null;
        return (id: id, title: '${album['title']}', cover: url);
      } catch (_) {
        // Offline or refused: ask again next time.
        _found.remove(key);
        return null;
      }
    });
  }

  final _years = <int, int>{};

  /// The year [t]'s album came out, for a source that doesn't say. Only from
  /// a release named like the album, so another one's year never shows.
  /// With [strict], a request that failed throws rather than being a null like
  /// "it has none", so the answer isn't kept.
  Future<int?> yearOf(Track t, {bool strict = false}) async {
    if (t.album == 'Unknown album') return null;
    final album = await albumOf(t);
    // A request that failed isn't kept, under either of the names asked for.
    final unanswered = !_found.containsKey(_key(t, t.rawTitle, t.rawArtist)) || (t.renamed && !_found.containsKey(_key(t, t.title, t.artist)));
    if (strict && album == null && unanswered) throw const FormatException('Deezer did not answer');
    if (album == null || plain(album.title) != plain(t.album)) return null;
    if (_years[album.id] case final year?) return year;
    try {
      final body = _answer(await _get(Uri.https('api.deezer.com', '/album/${album.id}')));
      final released = DateTime.tryParse('${body['release_date']}');
      if (released == null || released.year <= 1000) return null;
      return _years[album.id] = released.year;
    } catch (_) {
      if (strict) rethrow;
      return null; // Offline or refused: ask again next time.
    }
  }

  Future<List<CatalogSong>> songsOf(int album) async => [
    for (final r in await _data(Uri.https('api.deezer.com', '/album/$album/tracks', {'limit': '100'})))
      (
        title: '${r['title']}',
        artist: '${(r['artist'] as Map?)?['name']}',
        length: Duration(seconds: r['duration'] as int? ?? 0),
      ),
  ];
}
