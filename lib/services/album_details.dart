import 'dart:convert';

import 'package:html/parser.dart' as html;

import '../core/track.dart';
import '../sources/bandcamp.dart';
import '../sources/source.dart';

/// What stands under an album: when it came out, on which label, whose it is.
typedef AlbumFacts = ({DateTime? released, String? label, String? copyright});

/// The album's own source is asked first (JioSaavn, Bandcamp), then Deezer and
/// Apple fill in what it left out.
class AlbumDetails {
  AlbumDetails({Future<String> Function(Uri)? get}) : _get = get ?? getText;

  static final shared = AlbumDetails();

  final Future<String> Function(Uri) _get;
  final _known = <String, Future<AlbumFacts>>{};

  static const AlbumFacts none = (released: null, label: null, copyright: null);

  Future<AlbumFacts> of(String album, List<Track> tracks) {
    final first = tracks.firstOrNull;
    if (first == null) return Future.value(none);
    final key = '${first.id}\n$album';
    if (_known.length >= 40) _known.remove(_known.keys.first);
    return _known[key] ??= _find(album, first);
  }

  Future<AlbumFacts> _find(String album, Track first) async {
    var facts = none;
    final artist = Track.primaryArtist(first.rawArtist);
    final steps = <Future<AlbumFacts> Function()>[
      if (first.origin == TrackOrigin.saavn) () => _saavn(first.id.substring(first.id.indexOf(':') + 1)),
      if (first.origin == TrackOrigin.bandcamp) () => _bandcamp(first),
      if (artist != 'Unknown artist' && album != 'Unknown album') ...[() => _deezer(artist, album), () => _apple(artist, album)],
    ];
    var failed = false;
    for (final step in steps) {
      if (facts.released != null && facts.label != null && facts.copyright != null) break;
      try {
        final found = await step().timeout(const Duration(seconds: 12));
        facts = (released: facts.released ?? found.released, label: facts.label ?? found.label, copyright: facts.copyright ?? found.copyright);
      } catch (_) {
        failed = true;
      }
    }
    // Asked again next time when nothing came for want of an answer.
    if (failed && facts == none) _known.removeWhere((key, _) => key == '${first.id}\n$album');
    return facts;
  }

  static String? _text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim().replaceAll('&amp;', '&').replaceAll('&#039;', "'") : null;

  static DateTime? _date(Object? v) {
    final date = v is String ? DateTime.tryParse(v) : null;
    return date == null || date.year < 1900 ? null : date;
  }

  static String _plain(Object? s) => '$s'
      .toLowerCase()
      .replaceAll(RegExp(r'\s*[\(\[][^\)\]]*[\)\]]'), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  Future<AlbumFacts> _saavn(String id) async {
    final body = jsonDecode(await _get(Uri.https('www.jiosaavn.com', '/api.php', {
      '__call': 'song.getDetails', 'pids': id, '_format': 'json', '_marker': '0', 'ctx': 'web6dot0', 'api_version': '4',
    })));
    final song = body is Map ? ((body['songs'] as List?)?.firstOrNull ?? body[id]) : null;
    return song is Map ? fromSaavn(song) : none;
  }

  static AlbumFacts fromSaavn(Map<dynamic, dynamic> song) {
    final info = song['more_info'] is Map ? song['more_info'] as Map : song;
    return (released: _date(info['release_date']), label: _text(info['label']), copyright: _text(info['copyright_text']));
  }

  Future<AlbumFacts> _bandcamp(Track t) async {
    final page = t.uri?.substring(BandcampSource.scheme.length) ?? '';
    if (!BandcampSource.isPage(page)) return none;
    return fromBandcamp(await _get(Uri.parse(page)));
  }

  /// A Bandcamp page's structured data: the date and the copyright line.
  static AlbumFacts fromBandcamp(String body) {
    final script = html.parse(body).querySelector('script[type="application/ld+json"]')?.text;
    final data = script == null ? null : jsonDecode(script);
    if (data is! Map) return none;
    // "12 Mar 2021 00:00:00 GMT"
    final written = RegExp(r'^(\d{1,2}) ([A-Z][a-z]{2}) (\d{4})').firstMatch('${data['datePublished'] ?? ''}');
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final month = written == null ? 0 : months.indexOf(written[2]!) + 1;
    return (
      released: month == 0 ? null : DateTime(int.parse(written![3]!), month, int.parse(written[1]!)),
      label: null,
      copyright: _text(data['copyrightNotice']),
    );
  }

  Future<AlbumFacts> _deezer(String artist, String album) async {
    final found = jsonDecode(await _get(Uri.https('api.deezer.com', '/search/album', {'q': '$artist $album', 'limit': '10'})));
    final hit = ((found is Map ? found['data'] : null) as List? ?? const [])
        .whereType<Map>()
        .where((a) => _plain(a['title']) == _plain(album) && a['artist'] is Map && _plain((a['artist'] as Map)['name']) == _plain(artist))
        .firstOrNull;
    final id = hit?['id'];
    if (id is! int) return none;
    final full = jsonDecode(await _get(Uri.https('api.deezer.com', '/album/$id')));
    return full is Map ? (released: _date(full['release_date']), label: _text(full['label']), copyright: null) : none;
  }

  Future<AlbumFacts> _apple(String artist, String album) async {
    final found = jsonDecode(await _get(Uri.https('itunes.apple.com', '/search', {'term': '$artist $album', 'entity': 'album', 'limit': '10'})));
    final hit = ((found is Map ? found['results'] : null) as List? ?? const [])
        .whereType<Map>()
        .where((a) => _plain(a['collectionName']) == _plain(album) && _plain(a['artistName']) == _plain(artist))
        .firstOrNull;
    return hit == null ? none : (released: _date(hit['releaseDate']), label: null, copyright: _text(hit['copyright']));
  }
}
