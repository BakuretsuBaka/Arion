import '../core/track.dart';
import '../core/upload_title.dart';
import '../l10n/tr.dart';
import '../services/ytdlp.dart';

/// Songs from a pasted link to any site yt-dlp has an extractor for (Vimeo,
/// Mixcloud, Twitch and so on). Only those sites: yt-dlp's fallback that
/// searches any page for media is switched off, so an address it has no
/// extractor for fails at once instead of being opened. The user can allow it
/// for links they paste themselves.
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
  /// With [openedAny], a page no extractor knows is searched for media too,
  /// and reported to it when that found the song.
  static Future<Track> load(YtDlp ytdlp, String text, {void Function(String page)? openedAny}) async {
    final link = parse(text);
    if (link == null) throw Exception(tr('That isn’t a link yt-dlp can open'));
    bool unknown(YtDlpException error) => error.message.contains('No suitable extractor') || error.message.contains('Unsupported URL');
    final cant = Exception(tr('Arion can’t play links from that site'));
    try {
      final info = await ytdlp.info(link.toString(), onlyKnownSites: true);
      await UploadTitle.check(['${info['title']}']);
      return fromInfo(info, link.toString());
    } on YtDlpException catch (error) {
      if (!unknown(error)) rethrow;
      if (openedAny == null) throw cant;
    }
    final Track track;
    try {
      track = fromInfo(await ytdlp.info(link.toString(), onlyKnownSites: true, anyPage: true), link.toString(), searched: true);
    } on YtDlpException catch (error) {
      if (unknown(error)) throw cant;
      rethrow;
    }
    openedAny(track.uri!.substring('ytdlp:'.length));
    return track;
  }

  static Track fromInfo(Map<String, dynamic> info, String fallbackPage, {bool searched = false}) {
    if (info['_type'] == 'playlist' || info['entries'] != null) {
      throw Exception(tr('That link is a playlist; paste a link to one song'));
    }
    String? text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final page = text(info['webpage_url']) ?? fallbackPage;
    final site = (text(info['extractor_key']) ?? Uri.parse(page).host).toLowerCase();
    // The fallback's ids are made from file names, the same on many pages.
    final id = searched ? page : text(info['id']) ?? page;
    final track = text(info['track']);
    var title = track ?? text(info['title']) ?? 'Untitled';
    // It also numbers what it finds, even when there is only one.
    if (searched) title = title.replaceFirst(RegExp(r' \(1\)$'), '');
    final secs = info['duration'] is num ? (info['duration'] as num).toDouble() : null;
    final art = text(info['thumbnail']);
    final given = text(info['artist']) ?? text(info['creator']);
    final account = text(info['uploader']) ?? text(info['channel']);
    var artist = given ?? account;
    final asGiven = (artist, title);
    // As for YouTube and SoundCloud uploads. Not for a song the site names
    // itself, nor a page merely searched: its title is often "Page - Site".
    if (track == null) {
      final other = given != null && given.toLowerCase() != account?.toLowerCase();
      final named = other
          ? UploadTitle.naming(title, given)
          : (account == null ? null : UploadTitle.naming(title, account)) ?? (searched ? null : UploadTitle.split(title));
      if (named != null) (artist, title) = named;
      title = UploadTitle.clean(title);
    }
    final song = Track(
      id: 'site:$site:$id',
      title: title,
      artist: artist == null ? 'Unknown artist' : UploadTitle.spelled(artist),
      // Without one it is a single, named after itself.
      album: text(info['album']) ?? title,
      origin: TrackOrigin.site,
      artUrl: art != null && art.startsWith('http') ? art : null,
      duration: secs == null ? null : Duration(milliseconds: (secs * 1000).round()),
      uri: 'ytdlp:$page',
      pageUrl: page,
      downloadExtension: 'm4a',
    );
    if (track == null && (artist, title) != asGiven) UploadTitle.renamed[song] = true;
    return song;
  }
}
