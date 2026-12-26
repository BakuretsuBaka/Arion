import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/track.dart';
import '../core/upload_title.dart';
import '../sources/musify.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'deezer_catalog.dart';

/// Musify's search rows and many Mail.ru uploads don't name the album, and
/// for those Mail.ru shows a picture of the artist. Before such a song is
/// saved, this looks up the real album and cover. What a source already
/// knows is kept, and so is whatever can't be found.
class SongDetails {
  SongDetails({this.musify, Future<String> Function(Uri)? get, this.spacing = const Duration(seconds: 3), Future<String?> Function(String)? artistPhoto, this.sharpCover})
    : _get = get ?? getText,
      _artistPhoto = artistPhoto,
      _injected = get != null,
      _deezer = get == null ? DeezerCatalog.shared : DeezerCatalog(get: get);

  final DeezerCatalog _deezer;

  /// For the covers shown in lists and the player.
  static final shared = SongDetails(artistPhoto: YouTubeMusicSource().artistImage);

  final Future<String?> Function(String)? _artistPhoto;

  /// The large copy of a Musify cover, by artist and title: the same one the
  /// Now Playing screen shows.
  final Future<String?> Function(String artist, String title, String album)? sharpCover;

  /// Whether any song with no cover is looked up too (a setting, off by
  /// default: it sends the song's name out).
  static bool lookupAnyCover = false;

  /// A Mail.ru song with no picture, or only the artist's profile picture; with
  /// [lookupAnyCover], any song that has none.
  static bool needsCover(Track t) =>
      t.origin == TrackOrigin.mailru
          ? !_ownCover(t)
          : lookupAnyCover &&
                t.artUrl == null &&
                t.artPath == null &&
                t.artBytes == null &&
                !t.isRadio &&
                !t.isPodcast &&
                t.artist != 'Unknown artist' &&
                t.title.trim().isNotEmpty;

  /// For a place that can only show a web address (Discord): [needsCover], and
  /// also a song whose cover is only inside its file, or that has none a web
  /// address could show. Only with [lookupAnyCover], since that sends the
  /// song's name out.
  static bool needsWebCover(Track t) =>
      needsCover(t) ||
      lookupAnyCover &&
          !(t.artUrl?.startsWith('https://') ?? false) &&
          !t.isRadio &&
          !t.isPodcast &&
          t.artist != 'Unknown artist' &&
          t.title.trim().isNotEmpty;

  final _listCovers = <String, Future<String?>>{};
  final _knownCovers = <String, String>{};

  static String _coverKey(Track t) => '${t.id}|${t.artist}|${t.title}';

  /// The cover already found for [t], without asking.
  String? knownCover(Track t) => _knownCovers[_coverKey(t)];

  /// Songs whose [knownCover] is only the artist's photo, not a cover.
  final _photos = <String>{};
  bool showsArtistPhoto(Track t) => _photos.contains(_coverKey(t));

  Future<String?> _photoFor(String artist) async => _artistPhoto?.call(Track.primaryArtist(artist));

  /// What to show for a song that [needsCover]: Deezer's, else Apple's, else,
  /// when the source sent no picture at all, the artist's photo. Null when
  /// there is none of these, which leaves whatever the source sent.
  Future<String?> listCover(Track t) {
    final key = _coverKey(t);
    final known = _listCovers[key];
    if (known != null) return known;
    if (_listCovers.length >= 500) {
      _knownCovers.remove(_listCovers.keys.first);
      _listCovers.remove(_listCovers.keys.first);
    }
    return _listCovers[key] = () async {
      try {
        var url = (await _deezer.albumOf(t))?.cover ?? await _appleCover(t);
        // Last of all, and never instead of the source's own picture.
        if (url == null && t.artUrl == null && t.artist != 'Unknown artist') {
          url = await _photoFor(t.artist);
          if (url != null) _photos.add(key);
        }
        if (url != null) _knownCovers[key] = url;
        return url;
      } catch (_) {
        // Offline or refused: ask again next time.
        _listCovers.remove(key);
        return null;
      }
    }();
  }

  /// Whether [url] is no cover: nothing, or a picture taken from a video.
  static bool videoFrame(String? url) {
    if (url == null) return true;
    final u = Uri.tryParse(url);
    if (u == null) return false;
    bool on(String host) => u.host == host || u.host.endsWith('.$host');
    return on('ytimg.com') || on('dmcdn.net') || on('vimeocdn.com') && u.path.startsWith('/video/');
  }

  /// [t] with its song's real cover, when it is an upload Arion named from its
  /// title that only has a picture of the video. As it is when none is found
  /// soon enough.
  Future<Track> withUploadCover(Track t, {Duration wait = const Duration(seconds: 6)}) async {
    if (UploadTitle.renamed[t] != true || !videoFrame(t.artUrl) || t.artist == 'Unknown artist') return t;
    // Without the picture: a match of another length still gives its cover.
    final bare = Track(id: t.id, title: t.title, artist: t.artist, album: t.album, origin: t.origin, duration: t.duration);
    try {
      final url = await () async {
        return (await _deezer.albumOf(bare))?.cover ?? await _appleCover(bare);
      }()
          .timeout(wait);
      return url == null ? t : t.copyWith(artUrl: url);
    } catch (e) {
      debugPrint('No cover for this upload: ${e.runtimeType}');
      return t;
    }
  }

  Future<String?> _appleCover(Track t) async {
    if (!_injected && httpClient.offline) return null;
    final url = (await _fromCatalog(t))?.artUrl;
    return url == t.artUrl ? null : url;
  }

  final MusifySource? musify;
  final Future<String> Function(Uri) _get;
  final bool _injected;

  /// Apple's search refuses bursts, so lookups go one at a time, apart.
  final Duration spacing;
  Future<void> _queue = Future.value();
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  static bool _unnamed(Track t) => t.album.isEmpty || t.album == 'Unknown album' || t.album == t.rawTitle;

  /// A real cover from the source itself. Mail.ru uses the artist's profile
  /// picture (…/_avatarbig) when it has none.
  static bool _ownCover(Track t) => t.artUrl != null && !(t.origin == TrackOrigin.mailru && t.artUrl!.contains('_avatar'));

  Future<Track> complete(Track t) async {
    final full = await _details(t);
    if (t.origin != TrackOrigin.musify) return full;
    try {
      // Musify's own are about 250 px; without a match it stays.
      final url = await sharpCover?.call(t.rawArtist, t.rawTitle, full.album) ?? await MusifySource.pageCover(full);
      return url == null ? full : full.copyWith(artUrl: url);
    } catch (_) {
      return full;
    }
  }

  Future<Track> _details(Track t) async {
    if (t.origin != TrackOrigin.musify && t.origin != TrackOrigin.mailru) return t;
    if (t.origin == TrackOrigin.mailru && _ownCover(t) && !_unnamed(t)) return t;
    try {
      // Musify itself knows: the song's page links to its release.
      if (t.origin == TrackOrigin.musify) {
        if (!_unnamed(t)) return t;
        final release = await musify?.albumOf(t).timeout(const Duration(seconds: 15));
        final found = release?.where((x) => x.id == t.id).firstOrNull;
        if (found != null) {
          return t.copyWith(album: found.album, artUrl: found.artUrl, year: found.year, trackNumber: found.trackNumber);
        }
      }
    } catch (e) {
      debugPrint('No release for this song: ${e.runtimeType}');
    }
    var found = t;
    try {
      found = await _fromCatalog(t) ?? t;
    } catch (e) {
      debugPrint('Could not look up the album: ${e.runtimeType}');
    }
    if (found.origin != TrackOrigin.mailru || _ownCover(found)) return found;
    final other = await _deezer.albumOf(found);
    return other == null ? found : found.copyWith(album: _unnamed(found) ? other.title : found.album, artUrl: other.cover);
  }

  /// Guests are credited in too many ways to compare.
  static final _guests = RegExp(r'\s*[\(\[]\s*(feat|ft)\b[^\)\]]*[\)\]]|\s+(feat|ft)\.?\s.*$', caseSensitive: false);

  static String _name(Object? s) => '${s ?? ''}'.replaceAll(_guests, '').trim();

  /// Lowercase letters and digits only; other brackets stay, so a remix is
  /// not taken for the original.
  static String _plain(Object? s) => _name(s).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  static String _artist(Object? s) => _plain(Track.primaryArtist(_name(s)));

  Future<Track?> _fromCatalog(Track t) async {
    if (t.artist == 'Unknown artist') return null;
    final turn = _queue;
    final request = turn.then((_) async {
      final wait = spacing - DateTime.now().difference(_last);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      _last = DateTime.now();
      final term = '${Track.primaryArtist(_name(t.rawArtist))} ${_name(t.rawTitle)}';
      return _get(Uri.https('itunes.apple.com', '/search', {'term': term, 'entity': 'song', 'limit': '25'}));
    });
    _queue = request.then((_) {}, onError: (Object _) {});
    final body = jsonDecode(await request) as Map<String, dynamic>;
    return match(t, (body['results'] as List? ?? const []).whereType<Map>().toList());
  }

  /// The same song by title, artist and length; the artist's own release
  /// before a compilation, then the oldest. When only the length differs
  /// (another edit), just the cover is taken.
  static Track? match(Track t, List<Map> results) {
    List<Map> called(String title, String artist) => [
          for (final r in results)
            if (_plain(r['trackName']) == _plain(title) && _artist(r['artistName']) == _artist(artist) && r['collectionName'] is String) r,
        ];
    var named = called(t.rawTitle, t.rawArtist);
    if (named.isEmpty && t.renamed) named = called(t.title, t.artist);
    int compilation(Map r) => r['collectionArtistName'] == null ? 0 : 1;
    named.sort((a, b) {
      final own = compilation(a) - compilation(b);
      return own != 0 ? own : '${a['releaseDate']}'.compareTo('${b['releaseDate']}');
    });
    String? art(Map r) => (r['artworkUrl100'] as String?)?.replaceFirst('100x100bb', '600x600bb');
    final same = named.where((r) =>
        t.duration == null || r['trackTimeMillis'] is! int || ((r['trackTimeMillis'] as int) - t.duration!.inMilliseconds).abs() <= 5000);
    if (same.isEmpty) {
      return named.isEmpty || _ownCover(t) ? null : t.copyWith(artUrl: art(named.first));
    }
    // A real album name the song already has picks the matching release.
    final best = same.firstWhere((r) => !_unnamed(t) && _plain(r['collectionName']) == _plain(t.album), orElse: () => same.first);
    final name = (best['collectionName'] as String).replaceFirst(RegExp(r' - (Single|EP)$'), '');
    return t.copyWith(
      album: _unnamed(t) ? name : t.album,
      // Mail.ru's own album cover stays; a Musify release is only guessed here.
      artUrl: t.origin == TrackOrigin.mailru && _ownCover(t) ? null : art(best),
      year: DateTime.tryParse('${best['releaseDate']}')?.year,
      trackNumber: _unnamed(t) || _plain(name) == _plain(t.album) ? best['trackNumber'] as int? : null,
    );
  }
}
