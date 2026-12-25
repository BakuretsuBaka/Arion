import 'dart:convert';

import '../core/link_text.dart';
import '../sources/source.dart';
import 'playlist_import.dart' show ImportException;
import '../core/track.dart';
import '../sources/archive.dart';
import '../sources/mailru.dart';
import '../sources/zophar.dart';

/// The link to copy or show for a song from the web: its own page where its
/// source has one, not its album's.
String? publicSongLink(Track t) =>
    ZopharSource.shareLink(t) ?? ArchiveSource.shareLink(t) ?? MailRuSource.shareLink(t) ?? SongLink.share(t.pageUrl);

/// What song.link (Odesli) knows about a link from a service Arion can't read
/// itself: the song or album, and the same thing on services Arion can.
class SongLinkInfo {
  const SongLinkInfo({required this.isAlbum, required this.title, required this.artist, this.other});
  final bool isAlbum;
  final String title;
  final String artist;

  /// The same song or album on Deezer, else Spotify, else Apple Music.
  final String? other;
}

/// Amazon Music, Napster, Pandora, Yandex Music and song.link pages: asks
/// song.link which song or album a link is, so a friend's link can be played
/// from your own sources. Only the link itself is sent.
class SongLink {
  /// Off in Settings: nothing here is recognised then.
  static bool enabled = true;

  static final _amazonHost = RegExp(r'^music\.amazon\.(?:[a-z]{2,3}|co\.[a-z]{2}|com\.[a-z]{2})$');
  static final _yandexHost = RegExp(r'^music\.yandex\.(ru|com|kz|by|uz)$');
  static final _pandoraId = RegExp(r'^(TR|AL):?[A-Za-z0-9]*\d[A-Za-z0-9]*$');
  static final _amazonId = RegExp(r'^[A-Z0-9]{10}$');

  /// The song.link page that describes [text], or null when it isn't a link
  /// to a song or album on one of those services.
  static Uri? page(String text) {
    final uri = readableLink(text.trim());
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
    final seg = [for (final s in uri.pathSegments) if (s.isNotEmpty) s];
    if (seg.isEmpty) return null;
    final String? link;
    if (host == 'song.link' || host == 'album.link' || host == 'odesli.co') {
      // A page of theirs is read as it is.
      return Uri.https('song.link', uri.path, uri.hasQuery ? uri.queryParameters : null);
    } else if (_amazonHost.hasMatch(host)) {
      final id = seg.length >= 2 && _amazonId.hasMatch(seg[1]) ? seg[1] : null;
      if (id == null) return null;
      if (seg[0] == 'tracks') {
        // Only a track's own address makes song.link say "song", not "album".
        link = 'https://$host/albums/$id?trackAsin=$id';
      } else if (seg[0] == 'albums') {
        final track = uri.queryParameters['trackAsin'];
        link = track != null && _amazonId.hasMatch(track) ? 'https://$host/albums/$id?trackAsin=$track' : 'https://$host/albums/$id';
      } else {
        return null;
      }
    } else if ((host == 'napster.com' || host.endsWith('.napster.com'))) {
      if (!seg.contains('track') && !seg.contains('album')) return null;
      link = 'https://${uri.host}${uri.path}';
    } else if (host == 'pandora.com') {
      if (!seg.any(_pandoraId.hasMatch)) return null;
      link = 'https://www.pandora.com${uri.path}';
    } else if (_yandexHost.hasMatch(host)) {
      final i = seg.indexWhere((s) => s == 'track' || s == 'album');
      if (i < 0 || i + 1 >= seg.length || !RegExp(r'^\d+$').hasMatch(seg[i + 1])) return null;
      link = 'https://$host${uri.path}';
    } else {
      return null;
    }
    return Uri.parse('https://song.link/$link');
  }

  static bool handles(String text) => enabled && page(text) != null;

  /// Whether "Copy link" gives a song.link page (a setting, off by default).
  static bool shareAsSongLink = false;

  /// [url] as a song.link address, for the songs and albums of YouTube Music,
  /// SoundCloud and Tidal, which song.link knows; any other address (or
  /// playlist) is returned as it is, and so is [url] when the setting is off.
  static String? share(String? url) {
    if (url == null || !shareAsSongLink) return url;
    final uri = readableLink(url);
    if (uri == null || uri.scheme != 'https') return url;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
    final seg = [for (final s in uri.pathSegments) if (s.isNotEmpty) s];
    final known = switch (host) {
      'music.youtube.com' || 'youtube.com' =>
        (seg.firstOrNull == 'watch' && (uri.queryParameters['v'] ?? '').isNotEmpty) ||
            (seg.length == 2 && seg[0] == 'browse' && seg[1].startsWith('MPRE')),
      'soundcloud.com' =>
        seg.length == 2 && !const {'sets', 'likes', 'tracks', 'albums', 'reposts', 'followers', 'following', 'popular-tracks'}.contains(seg[1]),
      'tidal.com' || 'listen.tidal.com' =>
        (seg.firstOrNull == 'browse' ? seg.length == 3 : seg.length == 2) && const {'track', 'album'}.contains(seg[seg.length - 2]),
      _ => false,
    };
    return known ? 'https://song.link/$url' : url;
  }

  /// Asks song.link about [text]. [get] is for tests: the page's text.
  static Future<SongLinkInfo> lookup(String text, {Future<String> Function(Uri)? get}) async {
    final uri = page(text);
    if (uri == null) throw const ImportException('That song wasn’t found');
    final html = await (get ?? _get)(uri);
    return parse(html);
  }

  static Future<String> _get(Uri uri) async {
    final res = await httpClient.get(uri, headers: {'User-Agent': userAgent}).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw Exception('${uri.host} returned HTTP ${res.statusCode}');
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  /// The song or album a song.link page is about.
  static SongLinkInfo parse(String html) {
    final data = RegExp(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', dotAll: true).firstMatch(html)?.group(1);
    if (data == null) throw const ImportException('That song wasn’t found');
    final Map<String, dynamic> page;
    try {
      final props = (jsonDecode(data) as Map)['props'] as Map?;
      page = Map<String, dynamic>.from(((props?['pageProps'] as Map?)?['pageData'] as Map?) ?? const {});
    } on FormatException {
      throw const ImportException('That song wasn’t found');
    }
    final entity = page['entityData'] is Map ? page['entityData'] as Map : const {};
    var title = '${entity['title'] ?? ''}'.trim();
    var artist = '${entity['artistName'] ?? ''}'.trim();
    if (title.isEmpty || artist.isEmpty) {
      // "Title by Artist" is the page's own title.
      final og = RegExp(r'<meta property="og:title" content="([^"]*)"').firstMatch(html)?.group(1);
      final i = og?.lastIndexOf(' by ') ?? -1;
      if (og != null && i > 0) {
        title = _unescape(og.substring(0, i)).trim();
        artist = _unescape(og.substring(i + 4)).trim();
      }
    }
    if (title.isEmpty || artist.isEmpty) throw const ImportException('That song wasn’t found');
    final id = '${page['entityUniqueId'] ?? ''}'.split('|');
    final isAlbum = id.length > 1 ? id[1] == 'album' : entity['type'] == 'album';
    String? other;
    final links = <String, String>{};
    for (final section in (page['sections'] as List?) ?? const []) {
      for (final l in (section is Map ? section['links'] as List? : null) ?? const []) {
        if (l is Map && l['url'] is String && l['platform'] is String) links.putIfAbsent(l['platform'] as String, () => l['url'] as String);
      }
    }
    for (final platform in const ['deezer', 'spotify', 'appleMusic']) {
      if (links[platform] case final url?) {
        other = url;
        break;
      }
    }
    return SongLinkInfo(isAlbum: isAlbum, title: title, artist: artist, other: other);
  }

  static String _unescape(String s) =>
      s.replaceAll('&amp;', '&').replaceAll('&quot;', '"').replaceAll('&#39;', '\'').replaceAll('&#x27;', '\'');
}
