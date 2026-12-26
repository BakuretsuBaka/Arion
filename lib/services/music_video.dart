import 'package:html/parser.dart' as html;

import '../core/names.dart';
import '../core/track.dart';
import '../sources/musify.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';

/// Whether there is somewhere to look for [t]'s music video: its own Musify
/// page, or YouTube.
bool canFindVideo(Track t, {required bool youtube}) =>
    !t.isPodcast && !t.isRadio && t.remix == null && (youtube || _musifyPage(t) != null);

String? _musifyPage(Track t) {
  final page = t.pageUrl;
  return t.origin == TrackOrigin.musify && page != null && page.startsWith('${MusifySource.base}/') ? page : null;
}

/// The address of [t]'s music video on YouTube, asked for when you want it:
/// the one its Musify page embeds, else the best YouTube has. Null when
/// neither has any.
Future<String?> findMusicVideo(Track t, {YouTubeMusicSource? youtube, Future<String> Function(Uri) get = getText}) async {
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
    final artist = Track.primaryArtist(t.artist);
    id = pickVideo(await youtube.videos(artist == 'Unknown artist' ? t.title : '$artist ${t.title}'), artist: artist, title: t.title)?.id;
  }
  return id == null ? null : 'https://www.youtube.com/watch?v=$id';
}

/// The video a Musify song page plays.
String? videoOnMusify(String body) {
  final key = html.parse(body).querySelector('[data-video-key]')?.attributes['data-video-key'];
  return key != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(key) ? key : null;
}

/// The one of [hits] to open: of those naming the song, one from the artist's
/// own channel before one calling itself the official video, else the first.
VideoHit? pickVideo(List<VideoHit> hits, {required String artist, required String title}) {
  String plain(String s) => normalizeName(s).replaceAll(' ', '');
  final song = plain(title), who = plain(artist);
  final named = [for (final h in hits) if (song.isNotEmpty && plain(h.title).contains(song)) h];
  int score(VideoHit h) {
    final channel = plain(h.channel);
    final theirs = who.isNotEmpty && (channel == who || channel == '${who}vevo' || channel == '${who}official');
    final name = h.title.toLowerCase();
    return (theirs ? 8 : 0) +
        (h.official ? 4 : 0) +
        (name.contains('official music video') ? 2 : name.contains('official video') ? 1 : 0);
  }

  VideoHit? best;
  for (final h in named) {
    if (best == null || score(h) > score(best)) best = h;
  }
  return best ?? hits.firstOrNull;
}
