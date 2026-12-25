import 'game_soundtrack.dart';
import 'genres.dart';
import 'track.dart';

/// Songs that come from outside this device — shared playlist links and
/// backup files — are checked here before Arion stores or plays them.
///
/// Anyone can write such a link by hand, so nothing in it is trusted:
/// each field must have the right type, the id must belong to the source the
/// song claims, and the stream address must be the kind that source makes
/// (for example only archive.org addresses for Internet Archive songs, only
/// YouTube pages for yt-dlp). Local files are never accepted.
///
/// Returns null for a song that fails any check; callers skip it.
Track? trackFromExternalJson(Object? raw) {
  if (raw is! Map) return null;
  final j = raw.cast<Object?, Object?>();
  final id = j['id'];
  final origin = TrackOrigin.values.asNameMap()[j['origin']];
  if (id is! String || origin == null) return null;
  final prefix = _idPrefix[origin];
  if (prefix == null || !id.startsWith(prefix) || id.length == prefix.length) {
    return null;
  }
  if (origin == TrackOrigin.hifi && !RegExp(r'^hifi:\d+$').hasMatch(id)) return null;
  final uri = j['uri'];
  if (uri != null && (uri is! String || !_uriAllowed(origin, uri))) return null;
  if (origin == TrackOrigin.hifi && uri != null && uri != id) return null;
  final ext = _string(j['ext']);
  return Track(
    id: id,
    title: _string(j['title']) ?? 'Unknown',
    origin: origin,
    artist: _string(j['artist']) ?? 'Unknown artist',
    album: _string(j['album']) ?? 'Unknown album',
    artUrl: _webUrl(j['artUrl']),
    duration: switch (j['durationMs']) {
      final int ms when ms >= 0 => Duration(milliseconds: ms),
      _ => null,
    },
    uri: uri as String?,
    // A radio station's other addresses, checked like the first one.
    alternateUris: [
      for (final other in _list(j['alternateUris']))
        if (other is String && _uriAllowed(origin, other)) other,
    ].take(2).toList(),
    genres: cleanGenres(_list(j['genres']).whereType<String>()),
    pageUrl: _webUrl(j['pageUrl']),
    year: _int(j['year']),
    trackNumber: _int(j['trackNumber']),
    discNumber: _int(j['discNumber']),
    // Used in file names when the song is downloaded.
    downloadExtension: ext != null && RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext)
        ? ext
        : null,
    albumId: _string(j['albumId']),
    albumUrl: _webUrl(j['albumUrl']),
    gameRipPlatform: gamePlatform(_string(j['gameRipPlatform']) ?? ''),
    explicit: j['explicit'] == true,
    podcast: j['podcast'] == true,
  );
}

/// The id each source gives its songs (see lib/sources).
const _idPrefix = {
  TrackOrigin.saavn: 'saavn:',
  TrackOrigin.archive: 'archive:',
  TrackOrigin.musify: 'musify:',
  TrackOrigin.youtube: 'yt:',
  TrackOrigin.soundcloud: 'sc:',
  TrackOrigin.khinsider: 'khinsider:',
  TrackOrigin.zophar: 'zophar:',
  TrackOrigin.hifi: 'hifi:',
  TrackOrigin.bandcamp: 'bandcamp:',
  TrackOrigin.audius: 'audius:',
  TrackOrigin.mailru: 'mailru:',
  TrackOrigin.listenfree: 'listenfree:',
  TrackOrigin.link: 'link:',
  TrackOrigin.site: 'site:',
  TrackOrigin.radio: 'radio:',
  TrackOrigin.podcast: 'pod:',
};

bool _uriAllowed(TrackOrigin origin, String uri) => switch (origin) {
  TrackOrigin.archive => _https(uri, const ['archive.org']),
  TrackOrigin.hifi => RegExp(r'^hifi:\d+$').hasMatch(uri),
  TrackOrigin.musify => RegExp(r'^musify:[A-Za-z0-9_-]+$').hasMatch(uri),
  TrackOrigin.khinsider =>
    uri.startsWith('khinsider:') &&
        _https(uri.substring(10), const ['khinsider.com']),
  TrackOrigin.zophar => _https(uri, const ['fi.zophar.net']) &&
      Uri.parse(uri).path.startsWith('/soundfiles/') &&
      // The FLAC is what "Prefer FLAC" plays; the MP3 names the song.
      (Uri.parse(uri).path.toLowerCase().endsWith('.mp3') || Uri.parse(uri).path.toLowerCase().endsWith('.flac')),
  TrackOrigin.youtube =>
    uri.startsWith('ytdlp:') &&
        _https(uri.substring(6), const ['youtube.com', 'youtu.be']),
  TrackOrigin.soundcloud =>
    uri.startsWith('ytdlp:') &&
        _https(uri.substring(6), const ['soundcloud.com']),
  TrackOrigin.bandcamp =>
    uri.startsWith('bandcamp:') &&
        _https(uri.substring(9), const ['bandcamp.com']),
  TrackOrigin.audius => _https(uri, const ['api.audius.co']),
  TrackOrigin.mailru => _https(uri, const ['mail.ru']),
  // Played with only yt-dlp's site-specific extractors (see YtDlp.stream), so
  // an address no extractor knows fails without being opened.
  TrackOrigin.site => uri.startsWith('ytdlp:') && _webUrl(uri.substring(6)) != null,
  // Plain stream addresses fetched with no cookies or credentials.
  TrackOrigin.saavn || TrackOrigin.listenfree || TrackOrigin.radio || TrackOrigin.podcast || TrackOrigin.link => _webUrl(uri) != null,
  TrackOrigin.local => false,
};

/// An https address on one of [domains] or a subdomain of one.
bool _https(String url, List<String> domains) {
  final u = Uri.tryParse(url);
  if (u == null || u.scheme != 'https' || u.userInfo.isNotEmpty) return false;
  final host = u.host.toLowerCase();
  return domains.any((d) => host == d || host.endsWith('.$d'));
}

String? _webUrl(Object? v) {
  if (v is! String) return null;
  final u = Uri.tryParse(v);
  return u != null &&
          (u.scheme == 'https' || u.scheme == 'http') &&
          u.host.isNotEmpty
      ? v
      : null;
}

List<Object?> _list(Object? v) => v is List ? v : const [];
String? _string(Object? v) => v is String ? v : null;
int? _int(Object? v) => v is int ? v : null;
