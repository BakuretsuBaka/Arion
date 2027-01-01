import 'package:crypto/crypto.dart';
import 'arion_server.dart';
import '../core/remix.dart';
import 'dart:convert';
import '../core/isrc.dart';
import 'dart:async';

import 'page_share.dart';
import 'playlist_upload.dart';
import '../core/link_text.dart';
import '../ui/playlist_import_page.dart';
import 'settings.dart';
import 'song_details.dart';
import 'library.dart';
import 'page_songs.dart';
import '../ui/page_list_page.dart';
import 'song_match.dart';
import 'replacement.dart';
import 'album_match.dart';
import 'playlist_import.dart';
import 'songlink.dart';
import 'podcast_links.dart';
import 'jam.dart' show jamCodeIn;
import '../sources/podcasts.dart';
import '../ui/podcast_pages.dart' show openPodcastShow;
import 'song_code.dart';
import 'sharing.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../sources/musify.dart';
import '../sources/page_playlist.dart';
import '../sources/mailru.dart';
import '../sources/listenfree.dart';
import '../sources/bandcamp.dart';
import '../sources/audius.dart';
import '../sources/archive.dart';
import '../sources/direct_link.dart';
import '../sources/site_link.dart';
import 'ytdlp.dart';
import '../sources/hifi.dart';
import '../sources/netease.dart';
import '../sources/khinsider.dart';
import '../sources/saavn.dart';
import '../sources/soundcloud.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import '../sources/zophar.dart';
import '../ui/artist_page.dart';
import '../ui/collection_page.dart';
import '../ui/jam_page.dart';
import '../ui/widgets/open_once.dart';
import '../ui/now_playing.dart';
import '../ui/widgets/track_actions.dart' show openArtistOf, toast, openingToast;
import 'player.dart';
import 'user_library.dart';
import '../core/errors.dart';
import '../l10n/tr.dart';
import '../ui/widgets/tab_shell.dart';

enum LinkKind { song, album, playlist, artist }

/// What a music link points at: [source] id, kind and the source's own id.
/// The web link inside "arion://open?link=…", which iPhone's "Share → Arion"
/// sends. Null for anything else: only web links are handed on.
String? sharedLink(Uri uri) {
  if (uri.scheme != 'arion' || uri.host != 'open') return null;
  final link = uri.queryParameters['link'];
  return link != null && RegExp(r'^https?://', caseSensitive: false).hasMatch(link) ? link : null;
}

class MusicLink {
  const MusicLink(this.source, this.kind, this.id);
  final String source;
  final LinkKind kind;
  final String id;

  @override
  bool operator ==(Object other) =>
      other is MusicLink && other.source == source && other.kind == kind && other.id == id;
  @override
  int get hashCode => Object.hash(source, kind, id);
  @override
  String toString() => 'MusicLink($source, ${kind.name}, $id)';

  /// Parses links Arion can open; null for anything else.
  static MusicLink? parse(String text) {
    final uri = readableLink(text.trim());
    if (uri == null || !uri.hasScheme || !uri.scheme.startsWith('http')) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
    final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (host.endsWith('.bandcamp.com')) return _bandcamp(uri.host.toLowerCase(), seg);

    switch (host) {
      case 'music.youtube.com':
      case 'youtube.com':
        final v = uri.queryParameters['v'];
        if (seg.firstOrNull == 'watch' && v != null && v.isNotEmpty) return MusicLink('youtube', LinkKind.song, v);
        final list = uri.queryParameters['list'];
        if (seg.firstOrNull == 'playlist' && list != null && list.isNotEmpty) {
          // An album's "Share" link is a list too, told apart by its id.
          if (list.startsWith('OLAK5uy_')) return MusicLink('youtube', LinkKind.album, 'VL$list');
          return MusicLink('youtube', LinkKind.playlist, 'VL$list');
        }
        if (seg.length == 2 && seg[0] == 'browse') {
          if (seg[1].startsWith('MPRE')) return MusicLink('youtube', LinkKind.album, seg[1]);
          if (seg[1].startsWith('VL')) return MusicLink('youtube', LinkKind.playlist, seg[1]);
        }
        // A channel by its @name, with or without one of its tabs.
        if (seg.length <= 2 && (seg.firstOrNull?.startsWith('@') ?? false) && seg.first.length > 1) {
          return MusicLink('youtube', LinkKind.artist, seg.first);
        }
        if (seg.length == 2 && const {'channel', 'browse'}.contains(seg[0]) && seg[1].startsWith('UC')) {
          return MusicLink('youtube', LinkKind.artist, seg[1]);
        }
        return null;
      case 'youtu.be':
        return seg.length == 1 ? MusicLink('youtube', LinkKind.song, seg[0]) : null;

      case 'soundcloud.com':
      case 'on.soundcloud.com':
        // soundcloud.com/<artist>/<track>; sets (playlists), likes etc. aren't songs.
        const notSongs = {'sets', 'likes', 'tracks', 'albums', 'reposts', 'followers', 'following', 'popular-tracks'};
        if (host == 'on.soundcloud.com' && seg.length == 1) return MusicLink('soundcloud', LinkKind.song, uri.toString());
        const notArtists = {'discover', 'search', 'stream', 'you', 'upload', 'settings', 'charts', 'feed'};
        if (seg.isEmpty || notArtists.contains(seg[0]) || host == 'on.soundcloud.com') return null;
        if (seg.length == 1 || (seg.length == 2 && seg[1] == 'tracks')) {
          return MusicLink('soundcloud', LinkKind.artist, 'https://soundcloud.com/${seg[0]}');
        }
        if (seg.length == 2 && !notSongs.contains(seg[1])) {
          return MusicLink('soundcloud', LinkKind.song, 'https://soundcloud.com/${seg[0]}/${seg[1]}');
        }
        if (seg.length == 3 && seg[1] == 'sets') {
          return MusicLink('soundcloud', LinkKind.playlist, 'https://soundcloud.com/${seg[0]}/sets/${seg[2]}');
        }
        return null;

      case 'music.163.com':
        // NetEase desktop links can hold the address after #. Do not follow
        // arbitrary links or accept non-catalog ids from a shared address.
        final item = uri.fragment.startsWith('/') ? Uri.tryParse(uri.fragment) : uri;
        if (item == null || item.pathSegments.where((x) => x.isNotEmpty).length != 1) return null;
        final id = item.queryParameters['id'] ?? '';
        if (!NetEaseSource.numericId(id)) return null;
        final kind = const {'song': LinkKind.song, 'album': LinkKind.album, 'playlist': LinkKind.playlist, 'artist': LinkKind.artist}[item.pathSegments.where((x) => x.isNotEmpty).single];
        return kind == null ? null : MusicLink(NetEaseSource.sourceId, kind, id);
      case 'tidal.com':
      case 'listen.tidal.com':
        final item = seg.firstOrNull == 'browse' ? seg.skip(1).toList() : seg;
        if (item.length < 2) return null;
        final id = item.last;
        final type = item[item.length - 2];
        if (type == 'playlist' && HifiSource.playlistId(id)) {
          return MusicLink(HifiSource.sourceId, LinkKind.playlist, id);
        }
        if (!HifiSource.trackId(id)) return null;
        return switch (type) {
          'track' => MusicLink(HifiSource.sourceId, LinkKind.song, id),
          'album' => MusicLink(HifiSource.sourceId, LinkKind.album, id),
          'artist' => MusicLink(HifiSource.sourceId, LinkKind.artist, id),
          _ => null,
        };
      case 'jiosaavn.com':
        if (seg.length < 2) return null;
        final token = seg.last;
        return switch (seg.first) {
          'song' => MusicLink('saavn', LinkKind.song, token),
          'album' => MusicLink('saavn', LinkKind.album, token),
          'artist' when seg.length >= 3 => MusicLink('saavn', LinkKind.artist, Uri(scheme: 'https', host: 'www.jiosaavn.com', pathSegments: ['artist', seg[1], token]).toString()),
          'featured' || 's' => MusicLink('saavn', LinkKind.playlist, token),
          _ => null,
        };

      case 'archive.org':
        // A video file is named from its item. Audio files speak for
        // themselves and are read like any other link.
        if (seg.length >= 3 && seg[0] == 'download' && ArchiveSource.isVideoFile(seg.last)) {
          return MusicLink('archive', LinkKind.song, seg.sublist(1).join('/'));
        }
        // A file's page within an item is that one song.
        if (seg.length >= 3 && seg[0] == 'details' && ArchiveSource.isRecording(seg.last)) {
          return MusicLink('archive', LinkKind.song, seg.sublist(1).join('/'));
        }
        return seg.length >= 2 && seg[0] == 'details' ? MusicLink('archive', LinkKind.album, seg[1]) : null;

      case 'downloads.khinsider.com':
        if (seg.length < 3 || seg[0] != 'game-soundtracks' || seg[1] != 'album') return null;
        final game = 'https://downloads.khinsider.com/game-soundtracks/album/${seg[2]}';
        if (seg.length > 3) return MusicLink('khinsider', LinkKind.song, '$game/${Uri.encodeComponent(seg[3])}');
        // "#disc-number-title": a song of the album's list.
        return RegExp(r'^\d+-\d+-.').hasMatch(uri.fragment)
            ? MusicLink('khinsider', LinkKind.song, '$game#${uri.fragment}')
            : MusicLink('khinsider', LinkKind.album, game);
      case 'musify.club':
        // The site's other languages put theirs first: /en/track/… is /track/….
        if (seg.length == 3 && const {'ru', 'en', 'tr', 'de', 'es', 'pl', 'pt'}.contains(seg[0])) seg.removeAt(0);
        if (seg.length != 2) return null;
        return switch (seg[0]) {
          // A song's address ends in its number.
          'track' when RegExp(r'-\d+$').hasMatch(seg[1]) => MusicLink('musify', LinkKind.song, '${MusifySource.base}/track/${seg[1]}'),
          'release' => MusicLink('musify', LinkKind.album, '/release/${seg[1]}'),
          'artist' => MusicLink('musify', LinkKind.artist, '/artist/${seg[1]}'),
          'playlist' => MusicLink('musify', LinkKind.playlist, '/playlist/${seg[1]}'),
          'hits' when seg[1] == 'top100week' || seg[1] == 'top100month' => MusicLink('musify', LinkKind.playlist, '/hits/${seg[1]}'),
          _ => null,
        };
      case 'listenfree.in':
        if (seg.length != 2) return null;
        final kind = const {'player': LinkKind.song, 'album': LinkKind.album, 'artist': LinkKind.artist, 'playlist': LinkKind.playlist}[seg[0]];
        return kind == null ? null : MusicLink('listenfree', kind, seg[1]);
      case 'audius.co':
        if (seg.isEmpty || const {'trending', 'explore', 'search', 'library', 'feed', 'upload', 'settings', 'signin', 'signup', 'download'}.contains(seg[0])) return null;
        final page = 'https://audius.co/${seg.map(Uri.encodeComponent).join('/')}';
        if (seg.length == 1) return MusicLink('audius', LinkKind.artist, page);
        if (seg.length == 2) return MusicLink('audius', LinkKind.song, page);
        return switch (seg.length == 3 ? seg[1] : '') {
          'album' => MusicLink('audius', LinkKind.album, page),
          'playlist' => MusicLink('audius', LinkKind.playlist, page),
          _ => null,
        };
      case 'my.mail.ru':
        if (seg.length < 3 || seg[0] != 'music') return null;
        if (seg[1] == 'artists') return MusicLink('mailru', LinkKind.artist, seg[2]);
        if (seg.length == 3 && seg[1] == 'albums') return MusicLink('mailru', LinkKind.album, seg[2]);
        if (seg.length == 3 && seg[1] == 'playlists') return MusicLink('mailru', LinkKind.playlist, seg[2]);
        final file = seg.length == 3 && seg[1] == 'songs' ? RegExp(r'(?:^|-)([a-f0-9]{32})$').firstMatch(seg[2])?.group(1) : null;
        return file == null ? null : MusicLink('mailru', LinkKind.song, file);
      case 'fi.zophar.net':
        final file = ZopharSource.songFile(uri.toString());
        return file == null ? null : MusicLink('zophar', LinkKind.song, file.toString());

      case 'zophar.net':
        final page = ZopharSource.albumPage(uri.toString());
        return page == null ? null : MusicLink('zophar', LinkKind.album, page.toString());
    }
    return null;
  }

  static MusicLink? _bandcamp(String host, List<String> seg) {
    if (seg.length == 2 && (seg[0] == 'track' || seg[0] == 'album')) {
      return MusicLink('bandcamp', seg[0] == 'track' ? LinkKind.song : LinkKind.album, 'https://$host/${seg[0]}/${seg[1]}');
    }
    return seg.isEmpty || (seg.length == 1 && seg[0] == 'music') ? MusicLink('bandcamp', LinkKind.artist, 'https://$host/music') : null;
  }
}

/// Opens a music link: songs start playing, albums and playlists open
/// their page. Returns false if Arion can't open it.
Future<bool> _playMatchedSong(BuildContext context, String text, _Request request, {ImportedSong? known}) async {
  final sources = context.read<List<OnlineSource>>();
  final settings = context.read<SettingsService>();
  final library = context.read<LibraryService?>();
  final user = library != null && known != null ? context.read<UserLibrary>() : null;
  final navigator = Navigator.of(context);
  openingToast(context);
  try {
    final song = known ?? await PlaylistImport.songFromLink(text);
    final enabled = [for (final s in sources) if (!settings.offlineMode && settings.sourceEnabled(s.id)) s];
    final wanted = Track(id: 'link:$text', title: song.title, artist: song.artist, duration: song.duration, origin: TrackOrigin.link, uri: text);
    // The strict, quick match first; then the looser one playlist import uses.
    // For a code, a song saved from a turned-off source doesn't count.
    final mine = user == null ? library?.songLookup() : _lookup(library!, user, (t) => settings.sourceEnabled(t.origin.name));
    Isrcs.remember(wanted.id, song.isrc);
    final found = mine?.call(song.title, song.artist, song.duration) ??
        await findReplacement(wanted, enabled) ??
        await findSong('${song.artist} - ${song.title}', enabled, duration: song.duration, within: const Duration(seconds: 25), isrc: song.isrc, album: song.album);
    if (found == null) throw Exception('Not found');
    if (request.dropped) return true;
    await request.play(found);
    request.done();
    NowPlayingPage.open(navigator);
  } catch (e) {
    logError('Could not open a song link', e);
    if (context.mounted) toast(context, tr('Couldn’t find that song in your sources.'));
  }
  // Said why above, when it failed.
  return true;
}

/// The album behind a Spotify, Deezer or Apple Music link, opened from the
/// user's own sources. Nothing is imported or saved.
Future<bool> _openMatchedAlbum(BuildContext context, String text, _Request request) async {
  final sources = context.read<List<OnlineSource>>();
  final settings = context.read<SettingsService>();
  final navigator = Navigator.of(context);
  openingToast(context);
  try {
    final wanted = await PlaylistImport.fromLink(text);
    final album = await findAlbumResult(wanted, [for (final s in sources) if (settings.sourceEnabled(s.id)) s]);
    // A newer link has taken over meanwhile.
    if (request.dropped) return true;
    if (album == null) throw Exception('Not found');
    if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final source = album.source;
    final result = album.result;
    openOnce(
      navigator,
      'collection:${source.id}:${result.collectionId ?? result.pageUrl ?? result.title}',
      (_) => CollectionPage(
        title: result.title,
        subtitle: result.subtitle.isEmpty ? source.name : result.subtitle,
        tracks: album.tracks,
        artUrl: result.artUrl,
        pageUrl: result.pageUrl,
        isAlbum: true,
        icon: Icons.album_rounded,
      ),
    );
  } catch (e) {
    logError('Could not open an album link', e);
    if (context.mounted && !request.dropped) toast(context, tr('Couldn’t find that album in your sources.'));
  }
  return true;
}

/// The artist's page, from the user's own sources.
Future<bool> _openArtistLink(BuildContext context, String text, _Request request) async {
  openingToast(context);
  try {
    final name = await PlaylistImport.artistFromLink(text);
    if (!context.mounted || request.dropped) return true;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final stand = Track(id: 'link:$text', title: name, artist: name, origin: TrackOrigin.link, uri: text);
    await openArtistOf(context, stand, named: name, online: true);
  } catch (e) {
    logError('Could not open an artist link', e);
    if (context.mounted) toast(context, tr('No artist page found'));
  }
  return true;
}

Future<bool> _openShortLink(BuildContext context, String text, _Request request) async {
  openingToast(context);
  String? full;
  try {
    full = await PlaylistImport.resolveShort(text);
  } catch (e) {
    logError('Could not follow a short link', e);
  }
  if (!context.mounted) return true;
  if (full == null) {
    toast(context, tr('Arion can’t open this kind of link'));
    return true;
  }
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  return openMusicLink(context, full, request: request);
}

/// A link from a service Arion can't read (Amazon Music, Napster, Pandora,
/// Yandex Music, song.link): song.link says which song or album it is, and
/// that is looked for in the user's own sources.
Future<bool> _openViaSongLink(BuildContext context, String text, _Request request) async {
  openingToast(context);
  try {
    final info = await SongLink.lookup(text);
    if (!context.mounted) return true;
    if (info.isAlbum) {
      final other = info.other;
      if (other == null) throw Exception('Not found');
      return await _openMatchedAlbum(context, other, request);
    }
    // The same song on Deezer, Spotify or Apple Music has its exact length.
    ImportedSong? song;
    if (info.other case final other? when PlaylistImport.isSongLink(other)) {
      try {
        song = await PlaylistImport.songFromLink(other);
      } catch (_) {
        // The name from song.link will do.
      }
    }
    if (!context.mounted) return true;
    return await _playMatchedSong(context, text, request, known: song ?? ImportedSong(info.title, info.artist));
  } catch (e) {
    logError('Could not open a link through song.link', e);
    if (context.mounted) toast(context, tr('Couldn’t find that song in your sources.'));
  }
  return true;
}

/// The artist's page in the source whose link it is.
Future<bool> _openSourceArtist(BuildContext context, MusicLink link, _Request wanted) async {
  final sources = context.read<List<OnlineSource>>();
  T? src<T>() => sources.whereType<T>().firstOrNull;
  final navigator = Navigator.of(context);
  openingToast(context);
  try {
    final (OnlineSource? source, OnlineResult? artist) = switch (link.source) {
      'youtube' => (src<YouTubeMusicSource>(), await src<YouTubeMusicSource>()?.artistById(link.id)),
      HifiSource.sourceId => (src<HifiSource>(), await src<HifiSource>()?.artistById(link.id)),
      NetEaseSource.sourceId => (src<NetEaseSource>(), await src<NetEaseSource>()?.artistById(link.id)),
      'listenfree' => (src<ListenFreeSource>(), await src<ListenFreeSource>()?.artistById(link.id)),
      'audius' => (src<AudiusSource>(), await src<AudiusSource>()?.artistAt(link.id)),
      'saavn' => (src<SaavnSource>(), await src<SaavnSource>()?.artistAt(link.id)),
      'bandcamp' => (src<BandcampSource>(), await src<BandcampSource>()?.artistAt(link.id)),
      'musify' => (src<MusifySource>(), await src<MusifySource>()?.artistAt(link.id)),
      _ => (null, null),
    };
    // A newer link has taken over meanwhile.
    if (wanted.dropped) return true;
    if (source == null || artist == null) throw Exception('Not found');
    if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    openOnce(navigator, artistPageKey(artist.title), (_) => ArtistPage(artist: artist, source: source));
  } catch (e) {
    logError('Could not open an artist link', e);
    if (context.mounted && !wanted.dropped) toast(context, tr('No artist page found'));
  }
  return true;
}

/// The link [clipboard] holds, when that is all it holds; else null. Pasted
/// anywhere in the app it is opened, so ordinary text must not count.
String? pastedLink(String? clipboard) {
  final text = clipboard?.trim() ?? '';
  if (text.isEmpty || text.contains(RegExp(r'\s'))) return null;
  return ArionServer.shortLink(text) != null || SiteLink.parse(text) != null || PlaylistCode.decode(text) != null || SongCode.decode(text) != null ? text : null;
}

/// True, after saying so, when Offline mode rules out opening a link.
bool offlineLink(BuildContext context, [String? link]) {
  // A code names its song, so a downloaded copy is found without the network.
  if (!context.read<SettingsService>().offlineMode || (link != null && SongCode.decode(link) != null)) return false;
  toast(context, tr('Turn off Offline mode to open links'));
  return true;
}

/// The same code again is the same remix; another title, artist or effects
/// make it another.
@visibleForTesting
String codeRemixId(String song, String title, String? artist, RemixFx fx) =>
    sha256.convert(utf8.encode('$song\n$title\n${artist ?? ''}\n${jsonEncode(fx.toJson())}')).toString().substring(0, 12);

/// How many links have been opened, so only the latest one's message is taken
/// down when it is dropped.
var _opened = 0;

/// A link being opened. Looking it up can take long: once something else has
/// been picked, it no longer takes over.
class _Request {
  _Request(BuildContext context)
      : player = context.read<PlayerService>(),
        messenger = ScaffoldMessenger.maybeOf(context),
        _link = ++_opened {
    _mine = ++player.playRequests;
  }

  final PlayerService player;
  final ScaffoldMessengerState? messenger;
  final int _link;
  late final int _mine;

  /// The code of a remix: what is found is played with its effects.
  SongCode? remix;
  bool _otherLength = false;

  /// [song], or the remix a code makes of it.
  Track made(Track song) {
    final code = remix, fx = code?.fx;
    if (code == null || fx == null) return song;
    final length = song.duration, was = code.duration;
    var used = fx;
    final trimmed = fx.trimStart > Duration.zero || fx.trimEnd != null;
    // Another edit of the song: the trim may land elsewhere in it.
    _otherLength = trimmed && length != null && was != null && (length - was).abs() > const Duration(milliseconds: 2500);
    if (length != null && used.trimStart >= length) used = used.copyWith(trimStart: Duration.zero, trimEnd: () => null);
    final title = code.remixTitle ?? '${code.title} (Remix)';
    final id = codeRemixId(song.id, title, code.remixArtist, used);
    return Track(
      id: '${Remix.prefix}$id',
      origin: TrackOrigin.remix,
      title: title,
      artist: code.remixArtist ?? song.rawArtist,
      album: 'Remixes',
      artUrl: song.artUrl,
      artPath: song.artPath,
      artBytes: song.artBytes,
      duration: length == null ? null : used.lengthOf(length),
      genres: song.genres,
      explicit: song.explicit,
      remix: Remix(song, used),
    );
  }

  Future<void> play(Track song) {
    final t = made(song);
    return player.playQueue([t], from: t.artist);
  }

  /// Takes "Opening…" away, saying what may not be as the sender had it.
  void done() {
    if (!(messenger?.mounted ?? false)) return;
    messenger!.hideCurrentSnackBar();
    if (_otherLength) messenger!.showSnackBar(SnackBar(content: Text(tr('This copy has a different length, so the remix’s trim may be off.')), behavior: SnackBarBehavior.floating));
  }

  bool get dropped {
    if (player.playRequests == _mine) return false;
    if (_link == _opened && (messenger?.mounted ?? false)) messenger!.hideCurrentSnackBar();
    return true;
  }
}

/// The library's songs that are files here, or that [online] lets through.
LibrarySongLookup _lookup(LibraryService library, UserLibrary user, bool Function(Track) online) {
  bool hasFile(Track t) => user.playableFile(t) != null;
  return librarySongLookup([for (final t in library.tracks) if (hasFile(t) || online(t)) t], hasFile: hasFile, isLiked: user.isLiked);
}

/// Opens the page an Arion code is for.
Future<bool> _openPageCode(BuildContext context, SongCode code, CodeKind kind, _Request request) async {
  if (offlineLink(context)) return true;
  final link = code.link;
  switch (kind) {
    case CodeKind.show when link != null:
      if (PodcastLink.parse(link) case final podcast?) return _openPodcastLink(context, podcast, request);
      openPodcastShow(context, PodcastShow(feedUrl: link, title: code.title));
      return true;
    case CodeKind.artist:
      final known = link == null ? null : MusicLink.parse(link);
      if (known?.kind == LinkKind.artist && context.read<SettingsService>().sourceEnabled(known!.source)) {
        return openMusicLink(context, link!, request: request);
      }
      // By name, from your own sources.
      final stand = Track(id: 'link:${code.title}', title: code.title, artist: code.title, origin: TrackOrigin.link);
      await openArtistOf(context, stand, named: code.title, online: true);
      return true;
    case CodeKind.album || CodeKind.playlist when link != null && opensCollection(link):
      return openMusicLink(context, link, request: request);
    default:
      toast(context, tr('Arion can’t open this kind of link'));
      return true;
  }
}

/// A playlist someone uploaded: asks to add it.
Future<bool> _openUploadedPlaylist(BuildContext context, String link, _Request request) async {
  openingToast(context);
  try {
    final shared = await PlaylistUpload.read(link);
    if (shared == null || shared.tracks.isEmpty) throw const FormatException('No playlist there');
    // A newer link or song has taken over meanwhile.
    if (!context.mounted || request.dropped) return true;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    await addSharedList(context, shared.name, shared.tracks,
        by: shared.by, description: shared.description, cover: shared.cover, coverExt: shared.coverExt);
  } catch (e) {
    logError('Could not open an uploaded playlist', e);
    if (context.mounted && !request.dropped) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
  }
  return true;
}

/// Plays the song of an Arion code: your own copy of it, else by the link it
/// carries where your settings allow that, else looked for by name in your
/// sources. Offline, only your own copy.
Future<bool> _openSongCode(BuildContext context, SongCode code, String text, _Request request) async {
  if (code.kind case final kind?) return _openPageCode(context, code, kind, request);
  if (code.fx != null) request.remix = code;
  // A podcast episode's code: its link says which show and episode.
  if (code.link case final link? when PodcastLink.parse(link) != null) {
    if (offlineLink(context)) return true;
    return _openPodcastLink(context, PodcastLink.parse(link)!, request);
  }
  final song = ImportedSong(code.title, code.artist, duration: code.duration);
  final settings = context.read<SettingsService>();
  final library = context.read<LibraryService?>();
  final own = library == null ? null : _lookup(library, context.read<UserLibrary>(), (_) => false)(code.title, code.artist, code.duration);
  if (own != null) {
    final navigator = Navigator.of(context);
    await request.play(own);
    request.done();
    NowPlayingPage.open(navigator);
    return true;
  }
  if (settings.offlineMode) {
    toast(context, tr('That song isn’t downloaded.'));
    return true;
  }
  final link = code.link;
  if (link != null) {
    final known = MusicLink.parse(link);
    if (known?.kind == LinkKind.song && settings.sourceEnabled(known!.source)) return openMusicLink(context, link, otherwise: song, request: request);
    if (known == null && DirectLink.isAudio(link)) return _playAudioLink(context, link, request, otherwise: song);
    // Anyone can write a code: only sites yt-dlp knows, and nothing is
    // added to the pages you trust.
    if (known == null && await _playPage(context, link, request)) return true;
    if (!context.mounted) return true;
  }
  return _playMatchedSong(context, text, request, known: song);
}

/// The song on a page of a site yt-dlp knows; false when there is none.
Future<bool> _playPage(BuildContext context, String link, _Request request) async {
  final ytdlp = context.read<YtDlp?>();
  if (ytdlp == null) return false;
  final navigator = Navigator.of(context);
  final settings = context.read<SettingsService?>();
  openingToast(context);
  try {
    final t = await _withCover(await SiteLink.load(ytdlp, link), settings);
    if (request.dropped) return true;
    await request.play(t);
    request.done();
    NowPlayingPage.open(navigator);
    return true;
  } catch (e) {
    debugPrint('The code’s own page didn’t play: $e');
    return false;
  }
}

/// A show's page, or one of its episodes playing, from an Apple Podcasts,
/// fyyd.de or Spotify link.
Future<bool> _openPodcastLink(BuildContext context, PodcastLink link, _Request request) async {
  final source = context.read<PodcastSource>();
  final player = context.read<PlayerService>();
  final navigator = Navigator.of(context);
  openingToast(context);
  try {
    final found = await link.find(search: source.search);
    Track? episode;
    if (found.guid != null || found.audioUrl != null || found.title != null || link.named != null) {
      final feed = await source.feed(found.show.feedUrl);
      // By its guid, which is what remembers where you stopped in it.
      final id = found.guid == null ? null : PodcastSource.episodeId(found.show.feedUrl, found.guid!);
      episode = (feed.episodes.where((e) => e.id == id || e.id == 'pod:${link.named}').firstOrNull ??
              feed.episodes.where((e) => e.audioUrl == found.audioUrl).firstOrNull ??
              feed.episodes.where((e) => found.title != null && PodcastLink.plain(e.title) == PodcastLink.plain(found.title!)).firstOrNull)
          ?.toTrack();
    }
    if (request.dropped || !context.mounted) return true;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    if (episode == null) {
      openPodcastShow(context, found.show);
    } else {
      await player.playQueue([episode], from: found.show.title);
      NowPlayingPage.open(navigator);
    }
  } on UnknownShow {
    if (context.mounted) toast(context, tr('Couldn’t find that podcast. Shows only on Spotify can’t be played.'));
  } catch (e) {
    logError('Could not open a podcast link', e);
    if (context.mounted) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
  }
  return true;
}

/// What an online list holds; [others] reads the songs a long one has beyond
/// those read at once.
Future<({String? name, List<Track> tracks, Future<List<Track>> Function()? others})> _songsOf(
  List<OnlineSource> sources,
  MusicLink link,
  String text, {
  bool songList = false,
}) async {
  T? src<T>() => sources.whereType<T>().firstOrNull;
  String? name;
  // Reads the songs a long list has beyond those shown at once.
  Future<List<Track>> Function()? others;
  final List<Track> tracks = switch (link.source) {
    'youtube' => await (link.kind == LinkKind.album
            ? src<YouTubeMusicSource>()?.album(link.id)
            : src<YouTubeMusicSource>()?.playlist(link.id)) ??
        const [],
    'saavn' => await (link.kind == LinkKind.album
            ? src<SaavnSource>()?.album(link.id, pageUrl: text.trim())
            : src<SaavnSource>()?.playlist(link.id, pageUrl: text.trim())) ??
        const [],
    HifiSource.sourceId => await (link.kind == LinkKind.album
            ? src<HifiSource>()?.album(link.id)
            : src<HifiSource>()?.playlist(link.id)) ?? const [],
    NetEaseSource.sourceId => await (link.kind == LinkKind.album
            ? src<NetEaseSource>()?.album(link.id)
            : src<NetEaseSource>()?.playlistPage(link.id).then((found) {
                name = found.$1;
                return found.$2;
              })) ?? const [],
    'listenfree' => await (link.kind == LinkKind.album
            ? src<ListenFreeSource>()?.album(link.id)
            : src<ListenFreeSource>()?.playlist(link.id)) ??
        const [],
    'audius' => await src<AudiusSource>()?.collectionAt(link.id).then((found) {
          name = found?.$1;
          return found?.$2;
        }) ??
        const [],
    'bandcamp' => await src<BandcampSource>()?.album(link.id) ?? const [],
    'soundcloud' => await src<SoundCloudSource>()?.list(link.id, artist: songList).then((found) {
          name = found.$1;
          final soundcloud = src<SoundCloudSource>()!;
          if (found.$3) {
            others = () async {
              final seen = {for (final t in found.$2) t.id};
              return [...found.$2, for (final t in await soundcloud.rest(link.id)) if (seen.add(t.id)) t];
            };
          }
          return found.$2;
        }) ??
        const [],
    'mailru' => await src<MailRuSource>()?.list(link.kind == LinkKind.album ? 'albums' : 'playlists', link.id).then((found) {
          name = found.$1;
          return found.$2;
        }) ??
        const [],
    'archive' => await src<ArchiveSource>()?.expand(OnlineResult(
              title: link.id,
              subtitle: '',
              kind: ResultKind.collection,
              collectionId: link.id,
            )) ??
        const [],
    'khinsider' => await src<KhinsiderSource>()?.album(link.id) ?? const [],
    'zophar' => await src<ZopharSource>()?.album(link.id) ?? const [],
    'musify' => await src<MusifySource>()?.expand(OnlineResult(title: link.id.split('/').last, subtitle: '', kind: ResultKind.collection, collectionType: link.kind == LinkKind.playlist ? 'playlist' : 'album', collectionId: link.id)) ?? const [],
    _ => const [],
  };
  return (name: name, tracks: tracks, others: others);
}

/// Every song of an online album or playlist as it is now, by its page or the
/// key it was saved under. Empty when no source here knows it.
Future<List<Track>> songsAt(List<OnlineSource> sources, String key) async {
  final link = MusicLink.parse(key);
  if (link != null && const [LinkKind.album, LinkKind.playlist].contains(link.kind)) {
    final found = await _songsOf(sources, link, key);
    return found.others == null ? found.tracks : await found.others!();
  }
  // "Source:id", from a source whose lists have no page.
  for (final source in sources) {
    if (!key.startsWith('${source.name}:')) continue;
    return source.expand(OnlineResult(
      title: '',
      subtitle: '',
      kind: ResultKind.collection,
      collectionType: 'playlist',
      collectionId: key.substring(source.name.length + 1),
    ));
  }
  return const [];
}

/// [otherwise]: the song to look for by name when a song's link fails.
Future<bool> openMusicLink(BuildContext context, String text, {ImportedSong? otherwise, Object? request}) async {
  if (jamCodeIn(text) case final code?) {
    openPage(Navigator.of(context), MaterialPageRoute<void>(builder: (_) => JamPage(code: code)));
    return true;
  }
  final wanted = request is _Request ? request : _Request(context);
  if (ArionServer.shortLink(text) case final short?) {
    if (offlineLink(context)) return true;
    final long = await expandShortLink(context, short, wanted: () => !wanted.dropped);
    // Something else has been picked meanwhile.
    if (long == null || !context.mounted || wanted.dropped) return true;
    if (await openPlaylistCode(context, long) || !context.mounted) return true;
    return openMusicLink(context, long, otherwise: otherwise, request: wanted);
  }
  if (SongCode.decode(text) case final code?) return _openSongCode(context, code, text, wanted);
  if (PodcastLink.parse(text) case final podcast?) return _openPodcastLink(context, podcast, wanted);
  if (PlaylistUpload.isLink(text)) return _openUploadedPlaylist(context, text.trim(), wanted);
  final link = MusicLink.parse(text);
  if (link == null) {
    if (SongLink.handles(text)) return _openViaSongLink(context, text.trim(), wanted);
    // Spotify, Deezer and Apple Music: their audio can't be played, so a
    // playlist is imported and a song is looked for in your sources.
    if (PlaylistImport.isShortLink(text)) return _openShortLink(context, text.trim(), wanted);
    if (PlaylistImport.isArtistLink(text)) return _openArtistLink(context, text.trim(), wanted);
    if (PlaylistImport.isAlbumLink(text)) return _openMatchedAlbum(context, text.trim(), wanted);
    if (PlaylistImport.isImportLink(text)) {
      openPage(Navigator.of(context), MaterialPageRoute<void>(builder: (_) => PlaylistImportPage(link: text.trim())));
      return true;
    }
    if (PlaylistImport.isSongLink(text)) return _playMatchedSong(context, text.trim(), wanted);
    return DirectLink.isAudio(text) && await _playAudioLink(context, text, wanted);
  }
  if (link.kind == LinkKind.artist && link.source == 'mailru') {
    final source = context.read<List<OnlineSource>>().whereType<MailRuSource>().firstOrNull;
    if (source != null) {
      final artist = OnlineResult(title: link.id, subtitle: 'Artist', kind: ResultKind.artist, collectionId: link.id);
      openOnce(Navigator.of(context), artistPageKey(artist.title), (_) => ArtistPage(artist: artist, source: source));
      return true;
    }
  }
  var songList = false;
  if (link.kind == LinkKind.artist && link.source == 'soundcloud') {
    final source = context.read<List<OnlineSource>>().whereType<SoundCloudSource>().firstOrNull;
    final artist = await source?.artistAt(link.id).catchError((Object _) => null);
    // A newer link has taken over meanwhile.
    if (!context.mounted || wanted.dropped) return true;
    if (source != null && artist != null) {
      openOnce(Navigator.of(context), artistPageKey(artist.title), (_) => ArtistPage(artist: artist, source: source));
      return true;
    }
    // Without a page to show, their songs as a list.
    songList = true;
  }
  if (link.kind == LinkKind.artist && !songList) return _openSourceArtist(context, link, wanted);
  final sources = context.read<List<OnlineSource>>();
  final player = context.read<PlayerService>();
  final navigator = Navigator.of(context);
  openingToast(context);

  try {
    if (link.kind == LinkKind.song) {
      final library = context.read<LibraryService?>();
      final known = switch (link.source) {
        'youtube' => library?.byId('yt:${link.id}'),
        HifiSource.sourceId => library?.byId('${HifiSource.scheme}${link.id}'),
        NetEaseSource.sourceId => library?.byId('${NetEaseSource.scheme}${link.id}'),
        'musify' => library?.byId('musify:${link.id.split('-').last}'),
        'zophar' => library?.tracks.where((track) => ZopharSource.shareLink(track) == link.id).firstOrNull,
        'saavn' || 'soundcloud' => library?.tracks.where(
          (track) => track.pageUrl != null && MusicLink.parse(track.pageUrl!) == link,
        ).firstOrNull,
        'khinsider' || 'archive' || 'mailru' => library?.tracks.where(
          (track) => publicSongLink(track) != null && MusicLink.parse(publicSongLink(track)!) == link,
        ).firstOrNull,
        _ => null,
      };
      final ytdlp = context.read<YtDlp?>();
      final settings = context.read<SettingsService?>();
      Future<Track?> fromSource() => _songFrom(sources, link, text);
      final found = known?.isPlayable == true ? known! : await _withCover(await songOrFallback(fromSource, ytdlp, text), settings);
      final t = await _keepCover(found, library?.user);
      if (wanted.dropped) return true;
      await wanted.play(t);
      wanted.done();
      NowPlayingPage.open(navigator);
      return true;
    }

    final (:name, :tracks, :others) = await _songsOf(sources, link, text, songList: songList);
    // A newer link has taken over while this one was being read.
    if (wanted.dropped) return true;
    if (tracks.isEmpty) throw Exception('Nothing playable there');
    // An item that is one video is one song, not an album.
    if (link.source == 'archive' && tracks.length == 1 && ArchiveSource.isVideoFile(tracks.first.uri!)) {
      if (wanted.dropped) return true;
      await player.playQueue(tracks, from: tracks.first.artist);
      if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
      NowPlayingPage.open(navigator);
      return true;
    }
    if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final first = tracks.first;
    // A podcast opens as a show, which can be followed.
    if (link.source == 'archive' && first.isPodcast && context.mounted) {
      openPodcastShow(context, PodcastShow(feedUrl: ArchiveSource.pageOf(link.id), title: first.album, artUrl: first.artUrl));
      return true;
    }
    // A list's album link whose songs aren't from one album stays a list.
    final album = link.kind == LinkKind.album && !(link.id.startsWith('VL') && tracks.map((t) => t.albumId).toSet().length > 1);
    // The same link the source's own cards use, so ♡, share and Recently
    // played match the playlist whichever way it was opened.
    final page = switch (link.source) {
      'youtube' => YouTubeMusicSource.browseUrl(album ? tracks.first.albumId ?? link.id : link.id),
      'zophar' => link.id,
      HifiSource.sourceId => HifiSource.page(album ? 'album' : 'playlist', link.id),
      NetEaseSource.sourceId => NetEaseSource.page(album ? 'album' : 'playlist', link.id),
      _ => text.trim(),
    };
    openPage(navigator, MaterialPageRoute<void>(
      builder: (_) => CollectionPage(
        title: album ? first.album : name ?? (songList ? first.artist : tr('Playlist')),
        subtitle: album ? first.artist : songCountText(tracks.length),
        tracks: tracks,
        loader: others,
        artUrl: first.artUrl,
        isAlbum: album,
        pageUrl: page,
        playlistKey: album ? null : page,
        icon: album ? Icons.album_rounded : Icons.queue_music_rounded,
      ),
    ));
    return true;
  } catch (e) {
    if (otherwise != null && context.mounted) {
      return wanted.dropped ? true : _playMatchedSong(context, text.trim(), wanted, known: otherwise);
    }
    if (context.mounted) {
      toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
    }
    return true;
  }
}

/// A cover that came inside the song's file is only in memory: kept as the
/// song's own, unless it has one, it is still there after a restart.
Future<Track> _keepCover(Track t, UserLibrary? user) async {
  final cover = t.artBytes;
  if (cover == null || user == null || t.origin != TrackOrigin.khinsider) return t;
  if (user.coverPath(t.id) == null) await user.setCover(t.id, cover);
  return t.copyWith(artPath: user.coverPath(t.id));
}

/// A pasted upload's real cover in place of its video frame, if wanted.
Future<Track> _withCover(Track t, SettingsService? settings) async =>
    settings?.uploadCovers ?? false ? await SongDetails.shared.withUploadCover(t) : t;

/// The song at [link] on the site it belongs to, or behind an audio file's
/// address. Null or an error when there is none.
Future<Track?> songAtLink(String link, List<OnlineSource> sources, YtDlp? ytdlp) async {
  final at = MusicLink.parse(link);
  if (at != null) return at.kind == LinkKind.song ? songOrFallback(() => _songFrom(sources, at, link), ytdlp, link) : null;
  if (DirectLink.isAudio(link)) return (await DirectLink.load(link, known: (_) => false)).track;
  return ytdlp == null ? null : SiteLink.load(ytdlp, link);
}

Future<Track?> _songFrom(List<OnlineSource> sources, MusicLink link, String text) async {
  T? src<T>() => sources.whereType<T>().firstOrNull;
  return switch (link.source) {
    'youtube' => await src<YouTubeMusicSource>()?.song(link.id),
    HifiSource.sourceId => await src<HifiSource>()?.song(link.id),
    NetEaseSource.sourceId => await src<NetEaseSource>()?.song(link.id),
    'saavn' => await src<SaavnSource>()?.song(link.id, pageUrl: text.trim()),
    'soundcloud' => await src<SoundCloudSource>()?.fromLink(link.id),
    'musify' => await src<MusifySource>()?.song(link.id),
    'listenfree' => await src<ListenFreeSource>()?.songById(link.id),
    'zophar' => await src<ZopharSource>()?.song(link.id),
    'khinsider' => await src<KhinsiderSource>()?.song(link.id),
    'audius' => await src<AudiusSource>()?.songAt(link.id),
    'bandcamp' => (await src<BandcampSource>()?.album(link.id))?.firstOrNull,
    'mailru' => await src<MailRuSource>()?.song(link.id),
    'archive' => await src<ArchiveSource>()?.song(link.id.split('/').first, link.id.substring(link.id.indexOf('/') + 1)),
    _ => null,
  };
}

/// The song a source finds for its link; when it can't, what yt-dlp makes of
/// the same address. The source's own reason is the one reported.
Future<Track> songOrFallback(Future<Track?> Function() fromSource, YtDlp? ytdlp, String link) async {
  try {
    final t = await fromSource();
    if (t != null) return t;
    throw Exception('That song wasn’t found');
  } catch (e, trace) {
    if (ytdlp != null) {
      try {
        return await SiteLink.load(ytdlp, link);
      } catch (other) {
        logError('yt-dlp could not open a link either', other);
      }
    }
    Error.throwWithStackTrace(e, trace);
  }
}

/// Plays a link straight to an audio file on any website.
Future<bool> _playAudioLink(BuildContext context, String text, _Request request, {ImportedSong? otherwise}) async {
  final user = context.read<UserLibrary>();
  final navigator = Navigator.of(context);
  openingToast(context);
  try {
    final song = await DirectLink.load(text, known: (id) => user.stored(id) != null);
    if (song.cover != null && user.coverPath(song.track.id) == null) await user.setCover(song.track.id, song.cover!);
    final cover = user.coverPath(song.track.id);
    final t = cover == null ? song.track : song.track.copyWith(artPath: cover);
    if (request.dropped) return true;
    await request.play(t);
    request.done();
    NowPlayingPage.open(navigator);
  } catch (e) {
    if (otherwise != null && context.mounted) {
      return request.dropped ? true : _playMatchedSong(context, text, request, known: otherwise);
    }
    if (context.mounted) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
  }
  return true;
}

/// Plays a pasted link to a page on a site yt-dlp knows (not YouTube,
/// SoundCloud and the like, which have their own).
Future<void> openSiteLink(BuildContext context, String text) async {
  final player = context.read<PlayerService>();
  final ytdlp = context.read<YtDlp>();
  final user = context.read<UserLibrary>();
  final library = context.read<LibraryService?>();
  final settings = context.read<SettingsService>();
  final navigator = Navigator.of(context);
  final request = _Request(context);
  openingToast(context);
  try {
    // A page with its own player: its songs, on a page like an album's.
    final list = await PagePlaylist.load(text);
    if (list != null) {
      final songs = PageSongs(list, user, ownFiles: library?.ownFiles ?? const []);
      // A single song is read first, then played; a slow site isn't waited for.
      if (list.tracks.length == 1) await PageListPage.fill(songs, player).timeout(const Duration(seconds: 3), onTimeout: () {});
      // Moved on while it loaded: nothing opens over what you chose since.
      if (request.dropped) return;
      if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
      if (list.tracks.length == 1) {
        await player.playQueue(List.of(songs.tracks), from: songs.tracks.first.artist);
        NowPlayingPage.open(navigator);
      } else {
        unawaited(openPage(navigator, MaterialPageRoute<void>(builder: (_) => PageListPage(songs: songs, page: text.trim()))));
      }
      return;
    }
    final t = await _withCover(await SiteLink.load(ytdlp, text, openedAny: settings.genericLinks ? settings.trustPage : null), settings);
    if (request.dropped) return;
    await player.playQueue([t], from: t.artist);
    if (context.mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    NowPlayingPage.open(navigator);
  } catch (e) {
    if (context.mounted) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
  }
}
