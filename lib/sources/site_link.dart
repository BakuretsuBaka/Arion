import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/ytdlp.dart';

/// Songs from a pasted link to any site yt-dlp has an extractor for (Vimeo,
/// Mixcloud, Twitch and so on). Only those sites: yt-dlp's fallback that
/// searches any page for media is switched off, so an address it has no
/// extractor for fails at once instead of being opened.
class SiteLink {
  /// The address in [text] when it could be a link to a page, else null.
  static Uri? parse(String text) {
    final t = text.trim();
    if (t.isEmpty || t.contains(RegExp(r'\s'))) return null;
    final u = Uri.tryParse(t);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https') || !u.host.contains('.') || u.userInfo.isNotEmpty) {
      return null;
    }
    return u.removeFragment();
  }

  /// The song for [text]; throws a readable error when no extractor knows
  /// the address or the page is not one song.
  static Future<Track> load(YtDlp ytdlp, String text) async {
    final link = parse(text);
    if (link == null) throw Exception(tr('That isn’t a link yt-dlp can open'));
    final Map<String, dynamic> info;
    try {
      info = await ytdlp.info(link.toString(), onlyKnownSites: true);
    } on YtDlpException catch (error) {
      if (error.message.contains('No suitable extractor') || error.message.contains('Unsupported URL')) {
        throw Exception(tr('Arion can’t play links from that site'));
      }
      rethrow;
    }
    return fromInfo(info, link.toString());
  }

  static Track fromInfo(Map<String, dynamic> info, String fallbackPage) {
    if (info['_type'] == 'playlist' || info['entries'] != null) {
      throw Exception(tr('That link is a playlist; paste a link to one song'));
    }
    String? text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final page = text(info['webpage_url']) ?? fallbackPage;
    final site = (text(info['extractor_key']) ?? Uri.parse(page).host).toLowerCase();
    final id = text(info['id']) ?? page;
    final title = text(info['track']) ?? text(info['title']) ?? 'Untitled';
    final secs = info['duration'] is num ? (info['duration'] as num).toDouble() : null;
    final art = text(info['thumbnail']);
    return Track(
      id: 'site:$site:$id',
      title: title,
      artist: text(info['artist']) ?? text(info['creator']) ?? text(info['uploader']) ?? text(info['channel']) ?? 'Unknown artist',
      album: text(info['album']) ?? 'Unknown album',
      origin: TrackOrigin.site,
      artUrl: art != null && art.startsWith('http') ? art : null,
      duration: secs == null ? null : Duration(milliseconds: (secs * 1000).round()),
      uri: 'ytdlp:$page',
      pageUrl: page,
      downloadExtension: 'm4a',
    );
  }
}
