import '../core/track.dart';
import '../services/archive_account.dart';
import '../services/ytdlp.dart';
import 'bandcamp.dart';
import 'direct_streams.dart';
import 'hifi.dart';
import 'khinsider.dart';
import 'musify.dart';
import 'netease.dart';

/// A playable link plus any HTTP headers the server expects with it.
class ResolvedStream {
  const ResolvedStream(this.url, [this.headers, this.formatId]) : extension = null, lossless = false;
  const ResolvedStream.withExtension(this.url, this.extension, {this.lossless = false}) : headers = null, formatId = null;

  /// Known to be FLAC or ALAC (HiFi says so).
  final bool lossless;
  final String? extension;
  final String? formatId;
  final String url;
  final Map<String, String>? headers;
}

/// Turns a track's stored uri into something media_kit / http can open.
/// Most uris are already playable; Musify's are resolved to fresh signed links
/// that must be fetched with the same browser-like session headers.
class StreamResolver {
  StreamResolver(this.musify, this.ytdlp, this.khinsider, {this.archive, this.hifi, this.direct, BandcampSource? bandcamp})
    : bandcamp = bandcamp ?? BandcampSource();
  final BandcampSource bandcamp;
  final HifiSource? hifi;
  final MusifySource musify;

  /// Signed-in archive.org session, for items only members can play.
  final ArchiveAccount? archive;
  final KhinsiderSource khinsider;
  final YtDlp ytdlp;

  /// Asked for YouTube and SoundCloud songs before yt-dlp.
  final DirectStreams? direct;

  /// Whether yt-dlp may search this page for media, though it has no extractor
  /// for the site: only addresses the user pasted, with that setting on.
  bool Function(String page) anyPage = (_) => false;

  static const ytdlpScheme = 'ytdlp:';

  static bool usesYtDlp(Track t) => t.uri?.startsWith(ytdlpScheme) ?? false;

  bool needsResolve(Track t) =>
      (t.uri?.startsWith(MusifySource.scheme) ?? false) ||
      (t.uri?.startsWith(KhinsiderSource.scheme) ?? false) ||
      (t.uri?.startsWith(BandcampSource.scheme) ?? false) ||
      (t.uri?.startsWith(HifiSource.scheme) ?? false) ||
      usesYtDlp(t);

  Future<ResolvedStream> resolve(Track t, {String? excludeFormat}) async {
    // Catalog lookups are not stream URLs. The player can match the recording
    // in the user's enabled playback sources instead.
    if (t.uri?.startsWith(NetEaseSource.scheme) ?? false) {
      throw StateError('No direct audio from NetEase & Co.');
    }
    if (usesYtDlp(t)) {
      final page = t.uri!.substring(ytdlpScheme.length);
      // One of its links that didn't play is yt-dlp's turn, from the start.
      final failed = DirectStreams.isDirect(excludeFormat);
      if (failed) direct?.didNotPlay(page);
      final s = (excludeFormat == null && !ytdlp.offline ? await direct?.find(page) : null) ?? await ytdlp.stream(
        page,
        excludeFormat: failed ? null : excludeFormat,
        onlyKnownSites: t.origin == TrackOrigin.site,
        anyPage: anyPage(page),
      );
      return ResolvedStream(s.url, s.headers, s.formatId);
    }
    if (t.uri!.startsWith(KhinsiderSource.scheme)) return khinsider.stream(t);
    if (t.uri!.startsWith(BandcampSource.scheme)) return bandcamp.stream(t);
    if (t.uri!.startsWith(HifiSource.scheme)) {
      return (hifi ?? (throw StateError('HiFi source is unavailable'))).stream(t);
    }
    if (t.origin == TrackOrigin.archive &&
        (archive?.signedIn ?? false) &&
        ArchiveAccount.isArchiveUrl(t.uri!)) {
      return ResolvedStream(t.uri!, archive!.headers);
    }
    return needsResolve(t) ? musify.stream(t) : ResolvedStream(t.uri!);
  }
}
