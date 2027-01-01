import 'upload_title.dart';
import 'featured.dart';
import 'genres.dart';
import 'dart:typed_data';

import 'names.dart';
import 'remix.dart';

enum TrackOrigin { local, saavn, archive, musify, youtube, soundcloud, khinsider, radio, podcast, bandcamp, audius, mailru, listenfree, link, site, zophar, hifi, remix, netease }

extension TrackOriginLabel on TrackOrigin {
  String get label => switch (this) {
        TrackOrigin.local => 'Local',
        TrackOrigin.saavn => 'Saavn',
        TrackOrigin.archive => 'Internet Archive',
        TrackOrigin.musify => 'Musify',
        TrackOrigin.youtube => 'YouTube Music',
        TrackOrigin.soundcloud => 'SoundCloud',
        TrackOrigin.bandcamp => 'Bandcamp',
        TrackOrigin.audius => 'Audius',
        TrackOrigin.mailru => 'Mail.ru',
        TrackOrigin.listenfree => 'ListenFree',
        TrackOrigin.link => 'Web link',
        TrackOrigin.site => 'Website',
        TrackOrigin.khinsider => 'KHInsider',
        TrackOrigin.zophar => "Zophar's Domain",
        TrackOrigin.hifi => 'HiFi',
        TrackOrigin.netease => 'NetEase/Kugou',
        TrackOrigin.remix => 'Remix',
        TrackOrigin.radio => 'Radio',
        TrackOrigin.podcast => 'Podcast',
      };
}

class Track {
  Track({
    required this.id,
    required String title,
    required this.origin,
    String artist = 'Unknown artist',
    this.album = 'Unknown album',
    this.artUrl,
    this.artBytes,
    this.artPath,
    this.duration,
    this.uri,
    this.alternateUris = const [],
    String? pageUrl,
    this.path,
    this.openedFile,
    this.year,
    this.genres = const [],
    this.trackNumber,
    this.discNumber,
    this.addedAt,
    this.downloadExtension,
    this.albumId,
    this.albumUrl,
    this.gameRipPlatform,
    this.consoles,
    this.explicit = false,
    this.podcast = false,
    this.remix,
  }) : rawTitle = title,
       rawArtist = artist,
       pageUrl = pageUrl ?? _pageFromId(origin, id);

  /// What to do with "(feat. …)" in titles, a setting: 'off', 'list' (the
  /// guests' pages list the song too) or 'move' (from the title to the artist).
  static String featured = 'off';

  /// The same for "(prod. …)", a setting of its own.
  static String producers = 'off';

  static final _mayName = RegExp(r'feat|ft|with|prod', caseSensitive: false);
  static final _shown = <(String, String), ({String title, String artist, String credit})>{};
  static (String, String, int)? _shownFor;

  ({String title, String artist, String credit}) get _names {
    final plain = (title: rawTitle, artist: rawArtist, credit: rawArtist);
    if ((featured == 'off' && producers == 'off') || isRadio || isPodcast || rawArtist == 'Unknown artist' || !_mayName.hasMatch(rawTitle)) return plain;
    final now = (featured, producers, wholeArtistNames.length + namesRevision * 1000000);
    if (_shownFor != now || _shown.length > 20000) {
      _shown.clear();
      _shownFor = now;
    }
    return _shown[(rawTitle, rawArtist)] ??= () {
      var (title: title, artist: artist, credit: credit) = plain;
      for (final (mode, find) in [(featured, featuredIn), (producers, producersIn)]) {
        if (mode == 'off') continue;
        final found = find(title, credit);
        credit = [credit, ...found.guests].join(', ');
        if (mode == 'move') {
          title = found.title;
          artist = [artist, ...found.guests].join(', ');
        }
      }
      return (title: title, artist: artist, credit: credit);
    }();
  }

  /// As shown.
  String get title => _names.title;
  String get artist => _names.artist;

  /// The album as shown. A single's is named after its song, sometimes as
  /// the whole "Artist - Song (feat. …)", and is cleaned up like the title.
  /// Other albums keep their names.
  String get shownAlbum {
    if (isRadio || isPodcast || album == 'Unknown album') return album;
    var name = album;
    final named = UploadTitle.naming(name, rawArtist) ?? UploadTitle.naming(name, primaryArtist(rawArtist));
    if (named != null) name = UploadTitle.clean(named.$2);
    for (final (mode, find) in [(featured, featuredIn), (producers, producersIn)]) {
      if (mode == 'move') name = find(name, credit).title;
    }
    if (name == album) return album;
    // Only what names the song itself is a single's.
    String bare(String s) => normalizeName(featuredIn(producersIn(s, '').title, '').title);
    return bare(name) == bare(title) ? name : album;
  }

  /// Everyone whose song this is, guests named in the title included.
  String get credit => _names.credit;

  /// Mail.ru's search gives no page address, but every file has one. Also for
  /// songs saved before this.
  static String? _pageFromId(TrackOrigin origin, String id) {
    final file = origin == TrackOrigin.mailru && id.startsWith('mailru:') ? id.substring(7) : '';
    return RegExp(r'^[A-Za-z0-9]+$').hasMatch(file) ? 'https://my.mail.ru/music/songs/$file' : null;
  }

  /// Set for an Audio Lab remix: what it is made from and how. A remix has no
  /// address or file of its own, and is never taken for the original.
  final Remix? remix;

  /// Marked as having explicit lyrics by the source (shown as an "E").
  final bool explicit;

  final String id;
  /// The title and artist as the source or the file has them: what is saved
  /// and written to files. Lookups and matching go by these and [bareTitle],
  /// never by the shown ones, which a setting changes.
  final String rawTitle;
  final String rawArtist;
  final String album;
  final TrackOrigin origin;
  final String? artUrl;
  final Uint8List? artBytes;

  /// An extracted local cover, rebuilt by the scanner and kept out of backups.
  final String? artPath;
  final Duration? duration;

  /// Something media_kit can open: a local file path or http(s) URL.
  final String? uri;

  /// Other stream addresses supplied for the same radio station.
  final List<String> alternateUris;

  /// Web page for this track (used when it can't be streamed in-app).
  final String? pageUrl;

  /// Local file path for library tracks.
  final String? path;

  /// The file selected for this playback session, separate from the track's
  /// library download and deliberately omitted from saved track metadata.
  final String? openedFile;
  final int? year;

  /// What the source or the file's tags say, as [cleanGenres] writes them.
  /// Empty when none does; GenreLookup knows more for those.
  final List<String> genres;
  final int? trackNumber;

  /// Which disc of a multi-disc album (from the file's tags).
  final int? discNumber;
  final DateTime? addedAt;

  /// File extension to use when downloading (e.g. `m4a`, `mp3`).
  final String? downloadExtension;

  /// Source-specific album id (e.g. Saavn album token) for "Go to album".
  final String? albumId;

  /// The album's own web page, where [albumId] alone doesn't give it.
  final String? albumUrl;

  /// Canonical console name for an original game rip, when known.
  final String? gameRipPlatform;

  /// Every console a game soundtrack is for, comma separated: for searching
  /// only, unlike [gameRipPlatform], which says what recording this is.
  final String? consoles;

  /// Key used to group songs of the same album across local + online.
  /// Online tracks with no album name are treated as singles instead of one big "Unknown album".
  /// An archive.org album is told apart by its item instead of the artist: its
  /// songs often name different ones.
  ///
  /// It depends on which artist names are known to contain a separator, which
  /// grows while the app runs: it is made again when that changes, so every
  /// song of an album gets the same key whenever it was first looked at.
  String get albumKey {
    final known = namesKnown;
    if (_albumKey == null || _albumKeyNames != known) {
      _albumKeyNames = known;
      _albumKey = '${normalizeName(origin != TrackOrigin.local && album == 'Unknown album' ? rawTitle : album)}|'
          '${origin == TrackOrigin.archive ? id.split('/').first : normalizeName(primaryArtist(rawArtist))}';
    }
    return _albumKey!;
  }

  String? _albumKey;
  int _albumKeyNames = -1;

  /// The first of several credited artists: "A, B", "A & B", "A x B",
  /// "A feat. B" → "A".
  static String primaryArtist(String artist) {
    final lower = artist.toLowerCase();
    for (final name in wholeArtistNames) {
      if (!lower.startsWith(name)) continue;
      // Only as a whole name: followed by nothing, or by the next artist.
      if (lower.length == name.length || _artistSeparator.matchAsPrefix(artist, name.length) != null || artist.startsWith(', ', name.length)) {
        return artist.substring(0, name.length).trim();
      }
    }
    return artist.split(_artistSeparator).first.trim();
  }

  /// Names (lowercase) that are one artist despite a comma, "&" or "x": a few
  /// known ones, those a source listed as one, and those looked up since.
  static final wholeArtistNames = <String>{
    'tyler, the creator', 'earth, wind & fire', 'crosby, stills & nash', 'simon & garfunkel', 'hall & oates', 'above & beyond', 'chase & status',
  };

  /// Names (lowercase) the catalog says are no one artist, like "drake & the
  /// weeknd": the "& The" in them is a collaboration, not a band's name.
  static final notWholeArtistNames = <String>{};

  /// Your own say (lowercase names), which sources and the catalog don't
  /// overrule.
  static final yoursTogether = <String>{}, yoursApart = <String>{};
  static int namesRevision = 0;

  /// Changes when names may be told apart differently, so what was worked out
  /// from an artist line is worked out anew.
  static int get namesKnown => wholeArtistNames.length + namesRevision * 1000000;

  static void setYourNames(Iterable<String> together, Iterable<String> apart) {
    // What you took back no longer counts.
    wholeArtistNames.removeAll(yoursTogether);
    notWholeArtistNames.removeAll(yoursApart);
    yoursTogether
      ..clear()
      ..addAll(together);
    yoursApart
      ..clear()
      ..addAll(apart);
    wholeArtistNames
      ..addAll(yoursTogether)
      ..removeAll(yoursApart);
    notWholeArtistNames
      ..addAll(yoursApart)
      ..removeAll(yoursTogether);
    namesRevision++;
  }

  /// For a source that lists the artists one by one.
  static void learnArtists(Iterable<String> names) {
    for (final name in names) {
      final lower = name.trim().toLowerCase();
      if (_artistSeparator.hasMatch(name) && !yoursApart.contains(lower)) wholeArtistNames.add(lower);
    }
  }

  // Built once: albumKey is computed for every track when grouping.
  // An "x" before "&" or "feat" ends a name ("Lil Nas X & …"), joining nothing.
  static final _artistSeparator = RegExp(r',|&| feat\.? | ft\.? | [xX×] (?!&|,|feat\b|ft\b)');

  /// Album order: disc, then track number.
  static int compareAlbumOrder(Track a, Track b) {
    final disc = (a.discNumber ?? 1).compareTo(b.discNumber ?? 1);
    return disc != 0 ? disc : (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
  }

  Track withArt(String url) => copyWith(artUrl: url);

  /// A copy with some fields changed. One copy of the constructor call, so
  /// a new field can't be forgotten in one of several hand-written copies.
  Track copyWith({
    String? uri, String? path, Uint8List? artBytes, String? artPath, String? artUrl, String? title, String? artist,
    String? album, int? year, List<String>? genres, int? trackNumber, int? discNumber, Duration? duration, String? pageUrl, DateTime? addedAt,
    String? openedFile, List<String>? alternateUris,
    String? id, TrackOrigin? origin, String? albumId, String? albumUrl, String? gameRipPlatform, String? consoles, bool? explicit,
    bool? podcast, Remix? remix,
  }) => Track(
        id: id ?? this.id,
        title: title ?? rawTitle,
        origin: origin ?? this.origin,
        artist: artist ?? rawArtist,
        album: album ?? this.album,
        artUrl: artUrl ?? this.artUrl,
        artBytes: artBytes ?? this.artBytes,
        artPath: artPath ?? this.artPath,
        duration: duration ?? this.duration,
        uri: uri ?? this.uri,
        alternateUris: alternateUris ?? this.alternateUris,
        pageUrl: pageUrl ?? this.pageUrl,
        path: path ?? this.path,
        openedFile: openedFile ?? this.openedFile,
        year: year ?? this.year,
        genres: genres ?? this.genres,
        trackNumber: trackNumber ?? this.trackNumber,
        discNumber: discNumber ?? this.discNumber,
        addedAt: addedAt ?? this.addedAt,
        downloadExtension: downloadExtension,
        albumId: albumId ?? this.albumId,
        albumUrl: albumUrl ?? this.albumUrl,
        gameRipPlatform: gameRipPlatform ?? this.gameRipPlatform,
        consoles: consoles ?? this.consoles,
        explicit: explicit ?? this.explicit,
        podcast: podcast ?? this.podcast,
        remix: remix ?? this.remix,
      );

  Track withAddedAt(DateTime? at) => at == null ? this : copyWith(addedAt: at);

  /// [toJson] for anything that leaves this device (a shared playlist, a
  /// backup, sync). A downloaded song is played from its file, but that path
  /// means nothing elsewhere and names your folders: its web address goes
  /// instead, or none when it can't be told from the song's page.
  Map<String, dynamic> toPortableJson() {
    final j = toJson()..remove('path');
    if (remix case final r?) return j..remove('uri')..['remix'] = r.toPortableJson();
    if (fromJamHost) {
      return j..remove('uri')..remove('alternateUris')..remove('pageUrl')..remove('albumUrl');
    }
    final address = uri;
    if (address == null || !_filePath.hasMatch(address)) return j;
    final page = pageUrl;
    final source = switch (origin) {
      TrackOrigin.youtube || TrackOrigin.soundcloud || TrackOrigin.site => page == null ? null : 'ytdlp:$page',
      TrackOrigin.bandcamp => page == null ? null : 'bandcamp:$page',
      TrackOrigin.khinsider => page == null ? null : 'khinsider:$page',
      TrackOrigin.musify || TrackOrigin.hifi || TrackOrigin.netease => id,
      TrackOrigin.link => page,
      _ => null,
    };
    source == null ? j.remove('uri') : j['uri'] = source;
    return j;
  }

  /// A file on this device: `/…`, `C:\…`, `\\server\…`, `file:` or `content:`.
  static final _filePath = RegExp(r'^(/|[A-Za-z]:[\\/]|\\\\|file:|content:)');

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': rawTitle,
        'origin': origin.name,
        'artist': rawArtist,
        'album': album,
        if (artUrl != null) 'artUrl': artUrl,
        if (duration != null) 'durationMs': duration!.inMilliseconds,
        if (uri != null) 'uri': uri,
        if (alternateUris.isNotEmpty) 'alternateUris': alternateUris,
        if (pageUrl != null) 'pageUrl': pageUrl,
        if (path != null) 'path': path,
        if (year != null) 'year': year,
        if (genres.isNotEmpty) 'genres': genres,
        if (trackNumber != null) 'trackNumber': trackNumber,
        if (discNumber != null) 'discNumber': discNumber,
        if (downloadExtension != null) 'ext': downloadExtension,
        if (albumId != null) 'albumId': albumId,
        if (albumUrl != null) 'albumUrl': albumUrl,
        if (gameRipPlatform != null) 'gameRipPlatform': gameRipPlatform,
        if (consoles != null) 'consoles': consoles,
        if (explicit) 'explicit': true,
        if (podcast) 'podcast': true,
        if (remix != null) 'remix': remix!.toJson(),
      };

  factory Track.fromJson(Map<String, dynamic> j) => Track(
        id: j['id'] as String,
        title: j['title'] as String? ?? 'Unknown',
        origin: TrackOrigin.values.asNameMap()[j['origin']] ?? TrackOrigin.local,
        artist: j['artist'] as String? ?? 'Unknown artist',
        // A pasted link's song without an album is a single, also one saved before.
        album: switch (j['album'] as String?) {
          null || 'Unknown album' when const {'link', 'site'}.contains(j['origin']) => j['title'] as String? ?? 'Unknown',
          final album => album ?? 'Unknown album',
        },
        artUrl: j['artUrl'] as String?,
        duration: j['durationMs'] == null ? null : Duration(milliseconds: j['durationMs'] as int),
        uri: j['uri'] as String?,
        alternateUris: switch (j['alternateUris']) {
          final List values => List.unmodifiable(values.whereType<String>().take(2)),
          _ => const [],
        },
        pageUrl: j['pageUrl'] as String?,
        path: j['path'] as String?,
        year: j['year'] as int?,
        genres: j['genres'] is List ? cleanGenres((j['genres'] as List).whereType<String>()) : const [],
        trackNumber: j['trackNumber'] as int?,
        discNumber: j['discNumber'] as int?,
        downloadExtension: j['ext'] as String?,
        albumId: j['albumId'] as String?,
        albumUrl: j['albumUrl'] as String?,
        gameRipPlatform: j['gameRipPlatform'] as String?,
        consoles: j['consoles'] as String?,
        explicit: j['explicit'] == true,
        podcast: j['podcast'] == true,
        remix: switch (j['remix']) {
          {'source': final Map source, 'fx': final fx} => Remix(Track.fromJson(source.cast()), RemixFx.fromJson(fx)),
          _ => null,
        },
      );

  bool get isLocal => origin == TrackOrigin.local;
  bool get isPlayable => uri != null || openedFile != null || remix != null;

  /// Musify's lists name no album, so the title stands in until the song's own
  /// page has been asked.
  bool get albumIsPlaceholder => origin == TrackOrigin.musify && albumId == null && album == rawTitle;
  bool get isDownloadable => !isLocal && !isRadio && uri != null;

  /// A live radio station (see RadioBrowser): no length, no download,
  /// no lyrics; ♡ saves it to Your stations.
  bool get isRadio => origin == TrackOrigin.radio;

  static const jamHostPrefix = 'jam:';

  /// One of a Jam host's own files, played straight from their device. Its
  /// address is only good during the Jam and holds the Jam's key, so it is
  /// never saved: a copy of the file is (see UserLibrary.keepCopy).
  bool get fromJamHost => id.startsWith(jamHostPrefix);

  /// Said by the source to be a podcast, without coming from a feed: a file of
  /// an archive.org item in the Podcasts collection.
  final bool podcast;

  /// A podcast episode (see PodcastSource): remembers where you stopped.
  bool get isPodcast => podcast || origin == TrackOrigin.podcast;

  /// What the show of this episode is followed by; null for a song.
  String? get showFeed {
    final id = albumId;
    if (!isPodcast || id == null) return null;
    return origin == TrackOrigin.archive ? 'https://archive.org/details/$id' : id;
  }

  @override
  bool operator ==(Object other) => other is Track && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

String formatDuration(Duration? d) {
  if (d == null) return '--:--';
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}


/// Removes download-site watermarks that some MP3 sites put in tags, e.g.
/// "Zillakami [mp3xa.cc]", "Song (www.site.net)", "Album - musicsite.com".
const _domain = r'(?:www\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|net|org|cc|ru|me|info|biz|to|io|co|tv|fm|su|ws|in|pk|xyz|site|online|club|top|pro|us|uk|de|eu)';
final _bracketedSite = RegExp(r'\s*[\(\[\{]\s*' + _domain + r'\s*[\)\]\}]', caseSensitive: false);
final _trailingSite = RegExp(r'\s*[-–|@]\s*' + _domain + r'\s*$', caseSensitive: false);
final _leadingSite = RegExp(r'^\s*' + _domain + r'\s*[-–|]\s*', caseSensitive: false);

String cleanTag(String s) {
  final out = s.replaceAll(_bracketedSite, '').replaceAll(_trailingSite, '').replaceAll(_leadingSite, '').trim();
  return out.isEmpty ? s.trim() : out;
}
