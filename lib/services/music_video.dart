import 'package:html/parser.dart' as html;

import '../core/featured.dart';
import '../core/names.dart';
import '../core/track.dart';
import '../sources/musify.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';

/// Whether there is a video to open for [t] or somewhere to look for one: the
/// video link it came from, its own Musify page, or YouTube.
bool canFindVideo(Track t, {required bool youtube}) =>
    !t.isPodcast && !t.isRadio && t.remix == null && (youtube || _linkedVideo(t) != null || _youtubeId(t) != null || _musifyPage(t) != null);

const _videoSites = ['youtube.com', 'youtu.be', 'vimeo.com', 'odysee.com', 'dailymotion.com', 'dai.ly', 'twitch.tv', 'rumble.com', 'bilibili.com', 'nicovideo.jp', 'tiktok.com'];

/// The page of a video site [t] was added from by its link.
String? _linkedVideo(Track t) {
  if (t.origin != TrackOrigin.site && t.origin != TrackOrigin.link) return null;
  final page = t.pageUrl ?? t.uri?.replaceFirst('ytdlp:', '');
  final host = Uri.tryParse(page ?? '')?.host.toLowerCase() ?? '';
  return _videoSites.any((site) => host == site || host.endsWith('.$site')) ? page : null;
}

String? _youtubeId(Track t) {
  if (t.origin != TrackOrigin.youtube) return null;
  return RegExp(r'^yt:([A-Za-z0-9_-]{11})$').firstMatch(t.id)?.group(1);
}

String? _musifyPage(Track t) {
  final page = t.pageUrl;
  return t.origin == TrackOrigin.musify && page != null && page.startsWith('${MusifySource.base}/') ? page : null;
}

/// The address of [t]'s video, asked for when you want it. A song that is a
/// video itself (a link from YouTube, Vimeo, Odysee, …) opens that one; else
/// the one its Musify page embeds, else the best YouTube has. Null when there
/// is none.
Future<String?> findMusicVideo(Track t, {YouTubeMusicSource? youtube, Future<String> Function(Uri) get = getText}) async {
  if (_linkedVideo(t) case final page?) return page;
  if (_youtubeId(t) case final own?) {
    var isVideo = true;
    try {
      isVideo = youtube == null || await youtube.isVideo(own);
    } catch (_) {
      // Its own page, when that can't be told.
    }
    // Not so for YouTube Music's audio tracks, which only show the cover.
    if (isVideo) return 'https://www.youtube.com/watch?v=$own';
  }
  String? id;
  if (_musifyPage(t) case final page?) {
    try {
      id = videoOnMusify(await get(Uri.parse(page)));
    } catch (_) {
      // YouTube may still have it.
      if (youtube == null) rethrow;
    }
  }
  if (id == null && youtube != null) {
    final artist = Track.primaryArtist(t.rawArtist), title = bareTitle(t.rawTitle);
    id = pickVideo(await youtube.videos(artist == 'Unknown artist' ? title : '$artist $title'), artist: artist, title: title)?.id;
  }
  return id == null ? null : 'https://www.youtube.com/watch?v=$id';
}

/// The video a Musify song page plays.
String? videoOnMusify(String body) {
  final key = html.parse(body).querySelector('[data-video-key]')?.attributes['data-video-key'];
  return key != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(key) ? key : null;
}

/// Uploads that are only the sound, the words or another performance.
final _notTheVideo = RegExp(r'\b(lyrics?|audio|visuali[sz]er|karaoke|instrumental|cover|reaction|live|slowed|sped up|nightcore|8d|1 ?hour|loop|teaser|trailer|behind the scenes)\b');

/// The one of [hits] to open: of those naming the song, the one most surely
/// its music video (marked or titled as one, and from the artist), else the
/// first.
/// Failing that, the first naming the artist. A video naming neither is not
/// opened.
VideoHit? pickVideo(List<VideoHit> hits, {required String artist, required String title}) {
  String plain(String s) => normalizeName(s).replaceAll(' ', '');
  // "(Remastered)", "[feat. X]" and the like are often not in a video's title.
  final bare = plain(title.replaceAll(RegExp(r'\([^()]*\)|\[[^\[\]]*\]'), ' '));
  final song = bare.isEmpty ? plain(title) : bare;
  final who = artist == 'Unknown artist' ? '' : plain(artist);
  final named = [for (final h in hits) if (song.isNotEmpty && plain(h.title).contains(song)) h];
  int score(VideoHit h) {
    final channel = plain(h.channel);
    final theirs = who.isNotEmpty && (channel == who || channel == '${who}vevo' || channel == '${who}official');
    var name = h.title.toLowerCase();
    final video = name.contains('official music video') ? 6 : name.contains('music video') || name.contains('official video') || RegExp(r'\bm/?v\b').hasMatch(name) ? 4 : 0;
    // The song's own words say nothing about the upload ("Live and Let Die").
    for (final word in title.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))) {
      if (word.isNotEmpty) name = name.replaceAll(RegExp('\\b${RegExp.escape(word)}\\b'), ' ');
    }
    return (h.official ? 8 : 0) + video + (theirs ? 5 : 0) - (_notTheVideo.hasMatch(name) ? 12 : 0);
  }

  VideoHit? best;
  for (final h in named) {
    if (best == null || score(h) > score(best)) best = h;
  }
  return best ?? (who.isEmpty ? null : hits.where((h) => plain(h.title).contains(who)).firstOrNull);
}
