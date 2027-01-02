import 'widgets/tab_shell.dart';
import 'widgets/file_drop.dart';
import 'widgets/hide_keyboard.dart';
import 'widgets/pointer_popup.dart';
import 'widgets/result_cards.dart';
import 'widgets/copyable.dart';
import 'widgets/album_extras.dart';
import 'widgets/album_footer.dart';
import 'edit_track_dialog.dart';
import 'widgets/load_failed.dart';
import 'widgets/reload.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'cover_dialog.dart';
import 'widgets/editable_cover.dart';
import '../services/lyrics.dart';
import '../services/deezer_catalog.dart';
import '../services/artist_images.dart';
import '../services/artwork_cache.dart';
import '../services/page_share.dart';
import '../services/song_code.dart';
import 'song_code_dialog.dart';
import 'playlist_page.dart';
import '../core/album_artists.dart';
import '../core/play_context.dart';
import '../core/track.dart';
import '../services/downloads.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import '../services/sharing.dart';
import '../services/songlink.dart';
import '../sources/musify.dart';
import '../sources/source.dart';
import 'playlist_actions.dart';
import 'widgets/artist_links.dart';
import 'widgets/artwork.dart';
import 'widgets/mini_player.dart';
import 'widgets/playlist_track_tools.dart';
import 'widgets/track_table.dart';
import 'widgets/artist_menu.dart';
import 'widgets/card_menu.dart';
import 'widgets/track_actions.dart';
import 'widgets/song_selection.dart';
import 'widgets/track_tile.dart';
import 'widgets/when_settled.dart';
import 'podcast_pages.dart' show EpisodeTile;
import '../l10n/tr.dart';
import '../services/year_lookup.dart';
import '../services/genre_lookup.dart';
import '../services/library.dart';
import '../services/artist_memory.dart';
import 'artist_about.dart';
import 'artist_page.dart';
import 'widgets/open_once.dart';


/// The year of an album of [tracks]: the one most of its songs name (the
/// earlier of two equally common ones), or null when none does.
int? albumYear(List<Track> tracks) {
  final count = <int, int>{};
  for (final t in tracks) {
    if (t.year case final year? when year > 1000) count[year] = (count[year] ?? 0) + 1;
  }
  if (count.isEmpty) return null;
  final years = count.keys.toList()..sort((a, b) => count[a] != count[b] ? count[b]! - count[a]! : a - b);
  return years.first;
}

/// What a queue started from such a page is known by (see [PlayOwned]).
Object pageOwner(String title, {String? artist}) => ('page', title, artist);

/// Header + track list for albums, artists, Liked Songs and online collections.
class CollectionPage extends StatefulWidget {
  const CollectionPage({
    super.key,
    required this.title,
    required this.subtitle,
    this.tracks,
    this.loader,
    this.useLoadedAlbumTitle = false,
    this.artBytes,
    this.artPath,
    this.artUrl,
    this.isAlbum = false,
    this.icon = Icons.album_rounded,
    this.gradient,
    this.cover,
    this.isLikedSongs = false,
    this.artistName,
    this.pageUrl,
    this.playlistKey,
    this.mixKey,
    this.generated = false,
  });

  /// A list Arion made itself (On Repeat, …): no "save all" heart, which
  /// would like or unlike every song in it.
  final bool generated;

  /// The collection's page on its site; shared as is (not as an Arion link).
  final String? pageUrl;

  /// Set for a playlist from an online source: the heart saves it as one of
  /// your playlists (like Spotify) instead of liking every song.
  final String? playlistKey;

  /// Set for one of Arion's own playlists, which can be kept downloaded.
  final String? mixKey;

  /// Set for an artist page: the header shows the artist's photo.
  final String? artistName;

  /// Liked Songs itself: no "save all" button (it would unlike everything).
  final bool isLikedSongs;

  final String title;
  final String subtitle;
  final List<Track>? tracks;
  final Future<List<Track>> Function()? loader;
  final Uint8List? artBytes;
  final String? artPath;
  final String? artUrl;
  final bool isAlbum;
  final bool useLoadedAlbumTitle;
  final IconData icon;
  final Gradient? gradient;

  /// Shown as the page's picture instead of one made from the fields above.
  final Widget? cover;

  @override
  State<CollectionPage> createState() => _CollectionPageState();
}

final _songCount = RegExp(r'^\d+\s+(songs?|tracks?)$', caseSensitive: false);

class _CollectionPageState extends State<CollectionPage> {
  /// What the link button does, for ⌘C too.
  VoidCallback? _copyLink;

  Future<List<Track>>? _future;

  /// The album's name after it was changed here.
  String? _albumName;
  PlaylistTrackView _view = const PlaylistTrackView();

  /// The view Play was last pressed in: changed since, Play means the songs
  /// as they are listed now.
  PlaylistTrackView _played = const PlaylistTrackView();

  /// This album's shuffle button; albums start in order.
  bool _albumShuffle = false;

  List<Track>? _summaryList;
  List<Track> _sourceTracks = const [];
  List<Track> _downloadableTracks = const [];
  Duration _totalDuration = Duration.zero;
  (List<Track>, PlaylistTrackView, bool, int, int, int?, int?, int?)? _filterKey;
  List<Track> _visible = const [];
  List<Track> _playable = const [];
  (List<Track>, int, int, int)? _downloadCountKey;
  int _downloadedCount = 0;

  void _updateSummary(List<Track> list) {
    if (identical(_summaryList, list)) return;
    _summaryList = list;
    _sourceTracks = list.where((t) => t.isPlayable).toList();
    _downloadableTracks = _sourceTracks.where((t) => t.isDownloadable).toList();
    _totalDuration = list.fold(
      Duration.zero,
      (sum, track) => sum + (track.duration ?? Duration.zero),
    );
  }

  void _updateFilter(List<Track> list, UserLibrary user, bool offline) {
    final checkFiles = offline || _view.downloadedOnly;
    final key = (
      list,
      _view,
      offline,
      checkFiles ? user.downloadsRevision : 0,
      checkFiles ? user.availabilityRevision : 0,
      YearLookup.shared?.revision,
      GenreLookup.shared?.revision,
      _view.query.isEmpty ? 0 : context.read<LyricsService?>()?.searchRevision,
    );
    if (_filterKey == key) return;
    _filterKey = key;
    _visible = _view.apply(
      list,
      onDevice: (track) => user.playableFileForDisplay(track) != null,
      addedAt: user.likedAt,
    );
    _playable = !offline && identical(list, _visible)
        ? _sourceTracks
        : _visible
              .where(
                (track) => offline
                    ? user.playableFileForDisplay(track) != null
                    : track.isPlayable,
              )
              .toList();
  }

  int _countDownloaded(UserLibrary user) {
    final key = (
      _downloadableTracks,
      user.tracksRevision,
      user.downloadsRevision,
      user.availabilityRevision,
    );
    if (_downloadCountKey != key) {
      _downloadCountKey = key;
      _downloadedCount = _downloadableTracks
          .where((track) => user.downloadedPathForDisplay(track) != null)
          .length;
    }
    return _downloadedCount;
  }

  static final _year = RegExp(r'^(\d{4})?$');

  /// Looked up in the catalog for an album whose songs name no year.
  int? _catalogYear;
  String? _yearAsked;

  /// The year for the header, unless the line already names one ([parts]).
  String? _largeKey;
  Future<String?>? _large;
  String? _largeKnown;

  /// Musify's covers are small: Apple's large copy of the same album when it
  /// has it, else the one on a song's page.
  Future<String?>? _largeCover(List<Track> tracks, bool offline) {
    final first = tracks.firstOrNull;
    // With the picture in its file, if it has one.
    final own = first == null ? null : context.read<LibraryService?>()?.resolveForDisplay(first) ?? first;
    final wanted = !offline && widget.isAlbum && first != null && first.origin == TrackOrigin.musify && own?.artBytes == null && own?.artPath == null;
    final key = wanted ? '${MusifySource.covers}|${first.artist}|${first.album}' : null;
    if (key != _largeKey) {
      _largeKey = key;
      _largeKnown = wanted ? MusifySource.knownAlbumCover(first) : null;
      _large = wanted
          ? fetchedCover(MusifySource.sharperAlbumCover(first.artist, first.album).then((url) async => url ?? await MusifySource.pageCover(first)), context.read<ArtworkCache?>())
          : null;
    }
    return _large;
  }

  String? _shownYear(List<Track> tracks, Iterable<String> parts) {
    if (parts.any((part) => RegExp(r'^\d{4}$').hasMatch(part.trim()))) return null;
    final own = albumYear(tracks);
    if (own != null) return '$own';
    final first = tracks.firstOrNull;
    if (first == null) return null;
    final key = '${first.id}|${first.album}';
    if (_yearAsked != key) {
      _yearAsked = key;
      _catalogYear = null;
      DeezerCatalog.shared.yearOf(first).then((year) {
        if (mounted && _yearAsked == key && year != null) setState(() => _catalogYear = year);
      });
    }
    return _catalogYear?.toString();
  }

  /// Nothing about who: empty, a year, or just the source's name.
  bool _bareSubtitle(BuildContext context, String about) =>
      _year.hasMatch(about.trim()) || context.read<List<OnlineSource>>().any((s) => s.name == about.trim());

  String _title(List<Track> tracks) =>
      _albumName ?? (widget.useLoadedAlbumTitle ? tracks.firstOrNull?.album ?? widget.title : widget.title);

  /// For Recently played: Liked Songs, an album or an online playlist.
  PlayContext? _playContext(List<Track> tracks) {
    if (widget.isLikedSongs) return PlayContext.liked;
    if (!widget.isAlbum && widget.playlistKey == null) return null;
    return PlayContext.collection(
      title: _title(tracks),
      subtitle: widget.subtitle,
      isAlbum: widget.isAlbum,
      tracks: tracks,
      artUrl: widget.artUrl,
      pageUrl: widget.pageUrl,
      playlistKey: widget.playlistKey,
    );
  }

  /// The same songs under the same name are the same list: how the play button
  /// of a page Recently played doesn't keep tells that it is on.
  Object get _owner => pageOwner(widget.title, artist: widget.artistName);

  void _start(PlayContext? kept, VoidCallback play) =>
      kept == null ? context.read<PlayerService>().playOwned(_owner, play) : play();

  /// What the heart saves on this page: an online playlist (as one of your
  /// playlists) or an album. Null elsewhere (Liked Songs, artists, mixes).
  String? _saveKey(List<Track> list) =>
      widget.playlistKey ??
      (widget.isAlbum && list.isNotEmpty
          ? UserLibrary.albumSaveKey(_albumName == null ? list.first : list.first.copyWith(album: _albumName))
          : null);

  Playlist? _saved(UserLibrary user, String key) => widget.playlistKey != null
      ? user.savedPlaylist(key)
      : user.savedAlbum(key);

  Playlist _save(UserLibrary user, List<Track> tracks) {
    if (widget.playlistKey == null) {
      return user.saveAlbum(_title(tracks), tracks);
    }
    return saveOnlinePlaylist(user, widget.playlistKey!, widget.title, widget.subtitle, tracks);
  }

  /// The heart, like Spotify: saves the album / playlist to your library
  /// without downloading it, or removes it again.
  Future<void> _toggleSaved(String key, List<Track> tracks) async {
    final user = context.read<UserLibrary>();
    final saved = _saved(user, key);
    if (saved == null) {
      _save(user, tracks);
      toast(
        context,
        widget.playlistKey != null
            ? tr('Saved to your playlists')
            : tr('Saved to your library'),
      );
      return;
    }
    if (widget.playlistKey != null) {
      await confirmDeletePlaylist(context, saved);
      return;
    }
    await removeSavedAlbum(context, saved);
  }

  void _downloadAll(List<Track> songs) {
    final folder = context.read<SettingsService>().downloadFolder;
    final dl = context.read<DownloadService>();
    context.read<UserLibrary>().likeAll(songs);
    for (final t in songs) {
      dl.download(t, folder);
    }
    toast(context, tr('Downloading {0} songs to Liked Songs', [songs.length]));
  }

  /// The download button: downloading also saves, like Spotify.
  Future<void> _toggleDownload(String key, List<Track> tracks) async {
    final user = context.read<UserLibrary>();
    final saved = _saved(user, key) ?? _save(user, tracks);
    await setPlaylistOffline(context, saved, !user.isOffline(saved));
  }

  /// The download button on one of Arion's playlists: the same switch as on
  /// yours, without saving or liking anything.
  Future<void> _toggleMixDownload(String key, List<Track> tracks) async {
    final user = context.read<UserLibrary>();
    final mix = user.mix(key) ?? user.createMix(key, widget.title, tracks);
    await setPlaylistOffline(context, mix, !user.isOffline(mix));
    if (!user.isOffline(mix)) user.removeMix(mix);
  }

  @override
  void initState() {
    super.initState();
    if (widget.loader != null &&
        !(context.read<SettingsService?>()?.offlineMode ?? false)) {
      _future = widget.loader!();
    }
  }

  /// For a library album that came from an online source, fetch the complete album.
  void _loadFullAlbum(Track ref) {
    final loader = fullAlbumLoader(context.read<List<OnlineSource>>(), ref);
    if (loader == null || context.read<SettingsService>().offlineMode) return;
    setState(() {
      _future = loader();
    });
  }

  /// An online list is fetched again; one made of your own songs follows
  /// the files.
  void _reload() {
    final loader = widget.loader;
    if (loader != null && !context.read<SettingsService>().offlineMode) {
      setState(() {
        _future = loader();
      });
    } else {
      rescanLibrary(context);
    }
  }

  /// What online pages told about the artist of your own artist page. Reading
  /// it asks nobody, so it works in Offline mode.
  CarriedFacts _seenArtist(BuildContext context, String artist, List<Track> list) {
    final sources = context.read<List<OnlineSource>?>() ?? const <OnlineSource>[];
    final order = context.read<SettingsService?>()?.inSourceOrder(sources, (s) => s.id) ?? sources;
    return ArtistMemory.shared?.carried(artist, [for (final t in list) ...[t.title, t.album]], order: [for (final s in order) s.id]) ?? const CarriedFacts();
  }

  /// Their remembered listeners and followers, as their online pages show
  /// them; empty when none were seen.
  String _artistNumbers(BuildContext context, CarriedFacts seen) {
    final counts = seen.counts;
    final combine = context.select<SettingsService?, bool>((s) => s?.combineFollowers ?? true);
    // Without adding up: one count, picked as an online page picks it.
    final count = counts.isEmpty
        ? null
        : combine
        ? counts.values.reduce((a, b) => a + b)
        : counts['deezer'] ?? counts['soundcloud'] ?? counts.values.first;
    return [
      if (seen.monthly case final monthly?) tr('{0} monthly listeners', [monthly]),
      if (count != null) followerCountText(count),
    ].join(!desktopMenus ? '\n' : ' • ');
  }

  /// What your own artist page's ⋯ menu, up in the bar, offers for its songs,
  /// and those songs; both set as the page is built.
  List<(IconData, String, VoidCallback)> _pageActions = const [];
  List<Track> _listed = const [];

  /// On your own artist page with albums or playlists below: every song, or
  /// the first few.
  bool _allSongs = false;

  /// The albums that are mostly theirs, and your playlists with a song of
  /// theirs, as the online page has rows of them.
  (List<Album>, List<Playlist>) _theirs(BuildContext context, String artist, List<Track> list) {
    context.select((LibraryService? library) => library?.contentRevision);
    final user = context.read<UserLibrary>();
    final ids = {for (final t in list) t.id};
    return (
      [
        for (final a in context.read<LibraryService?>()?.albums ?? const <Album>[])
          if (!a.isSingle && a.tracks.where((t) => ids.contains(t.id)).length * 2 > a.tracks.length) a,
      ],
      [
        for (final playlist in user.playlists)
          if (playlist.trackIds.any((id) => ids.contains(id) || credits(user.stored(id)?.artist ?? '', artist))) playlist,
      ],
    );
  }

  List<Widget> _theirRows(BuildContext context, List<Album> albums, List<Playlist> playlists) {
    final scheme = Theme.of(context).colorScheme;
    Widget heading(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(label, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
    );
    Widget card({required Widget cover, required String name, required String sub, required VoidCallback open, required void Function([Offset? at]) menu}) => InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: open,
      onLongPress: menu,
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        AspectRatio(aspectRatio: 1, child: cover),
        const SizedBox(height: 8),
        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
      ]),
    );
    return [
      if (albums.isNotEmpty) ...[
        heading(tr('Albums')),
        CardRow(children: [
          for (final a in albums)
            card(
              cover: Artwork(file: a.artPath, bytes: a.artBytes, url: a.artUrl, radius: 16, icon: Icons.album_rounded),
              name: a.name,
              sub: songCountText(a.tracks.length),
              open: () => openOnce(Navigator.of(context), albumPageKey(a.tracks.first.albumKey), (_) => CollectionPage(
                  title: a.name, subtitle: a.artist, tracks: a.tracks, artBytes: a.artBytes, artUrl: a.artUrl, artPath: a.artPath,
                  isAlbum: true, icon: Icons.album_rounded)),
              menu: ([at]) => CardCollection(title: a.name, subtitle: a.artist, isAlbum: true, tracks: a.tracks,
                  leading: Artwork(file: a.artPath, bytes: a.artBytes, url: a.artUrl, size: 48, radius: 6, icon: Icons.album_rounded))
                  .showMenu(context, at: at),
            ),
        ]),
      ],
      if (playlists.isNotEmpty) ...[
        heading(tr('Playlists')),
        CardRow(children: [
          for (final playlist in playlists)
            card(
              cover: LayoutBuilder(builder: (context, box) => PlaylistCover(playlist: playlist, size: box.maxWidth, radius: 16)),
              name: playlist.name,
              sub: songCountText(playlist.trackIds.length),
              open: () => openPage(Navigator.of(context), MaterialPageRoute<void>(builder: (_) => PlaylistPage(playlist: playlist))),
              menu: ([at]) => showPlaylistMenu(context, playlist, at: at),
            ),
        ]),
      ],
    ];
  }

  /// "Fans also like", where it was seen. Not offline: the cards open online
  /// pages.
  Widget _artistFans(BuildContext context, CarriedFacts seen) {
    final from = context.read<List<OnlineSource>?>()?.where((s) => s.id == seen.fansFrom).firstOrNull;
    if (from == null || seen.fans.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Text(tr('Fans also like'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      ),
      CardRow(children: [for (final fan in seen.fans) ArtistCard(result: fan, source: from)]),
    ]);
  }

  /// The ⋯ menu of your own artist page, with what online pages told about them.
  Widget _ownArtistMenu(BuildContext context, String artist, List<Track> list, bool offline) {
    final sources = context.read<List<OnlineSource>?>() ?? const <OnlineSource>[];
    CarriedFacts seen() => _seenArtist(context, artist, list);
    void open(String id, OnlineResult page) {
      final source = sources.where((s) => s.id == id).firstOrNull;
      if (source != null) openOnce(Navigator.of(context), artistPageKey(page.title), (_) => ArtistPage(artist: page, source: source));
    }

    final known = seen();
    return ArtistMenu(
      name: artist,
      extra: () => _pageActions,
      offline: offline,
      songs: () async => list,
      about: known.about == null ? null : () => showRememberedAbout(context, name: artist, carried: seen()),
      // Offline, the names are still listed, but no online page opens.
      members: () => [for (final m in seen().members) offline ? (group: m.group, name: m.name, years: m.years, picture: m.picture, artist: null) : m],
      openMember: (member) => open('musify', member),
      memberOf: () => offline ? const [] : seen().memberOf,
      openBand: open,
      links: () => seen().links,
      support: () => seen().support,
      merch: () {
        final shop = seen().merch;
        return shop == null ? null : () async => shop;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Copyable(onCopy: () => _copyLink, child: Reloadable(onReload: _reload, child: Scaffold(
      appBar: AppBar(actions: [
        if (widget.artistName case final artist? when !widget.generated)
          // (Built after the page's songs and actions are known.)
          Builder(builder: (context) => _ownArtistMenu(context, artist, _listed,
              context.select<SettingsService?, bool>((s) => s?.offlineMode ?? false))),
      ]),
      bottomNavigationBar: const MiniPlayer(),
      body: _dropSpot(_future == null
          ? _body(context, widget.tracks ?? const [])
          : FutureBuilder<List<Track>>(
              future: _future,
              builder: (context, snap) {
                // (While it is tried again, the old error is still there.)
                if (snap.hasError && snap.connectionState == ConnectionState.done) {
                  final fallback = widget.tracks;
                  if (fallback != null && fallback.isNotEmpty) {
                    return _body(context, fallback, partial: true);
                  }
                  return LoadFailed.of(snap.error!, onRetry: _reload);
                }
                if (!snap.hasData) {
                  return _body(
                    context,
                    widget.tracks ?? const [],
                    loading: true,
                  );
                }
                final tracks = snap.data!;
                return _body(
                  context,
                  tracks.isEmpty ? widget.tracks ?? const [] : tracks,
                  partial: tracks.isEmpty,
                );
              },
            )),
    )));
  }

  Widget _dropSpot(Widget child) => widget.isLikedSongs ? FileDrop.liked(child: child) : child;

  Widget _body(
    BuildContext context,
    List<Track> list, {
    bool loading = false,
    bool partial = false,
  }) {
    final player = context.read<PlayerService>();
    final user = context.read<UserLibrary>();
    context.select(
      (UserLibrary library) => (
        library.tracksRevision,
        library.availabilityRevision,
        library.downloadsRevision,
      ),
    );
    final scheme = Theme.of(context).colorScheme;
    final offline = context.select<SettingsService?, bool>(
      (s) => s?.offlineMode ?? false,
    );
    _updateSummary(list);
    // Years looked up for a year: search arrive one by one.
    if (_view.query.toLowerCase().contains('genre:')) context.select((LibraryService? _) => GenreLookup.shared?.revision);
    if (_view.query.toLowerCase().contains('year:')) context.select((LibraryService? _) => YearLookup.shared?.revision);
    if (_view.query.isNotEmpty) context.select((LyricsService? l) => l?.searchRevision);
    _updateFilter(list, user, offline);
    final sourceTracks = _sourceTracks;
    final visible = _visible;
    final playable = _playable;
    final title = _title(list);
    // While this album plays, its button shows and shuffles what you hear.
    final (playingThis, queueShuffled) = context.select<PlayerService, (bool, bool)>(
      (p) => (widget.isAlbum && p.current != null && p.playingFrom == title, p.shuffle),
    );
    final albumShuffle = playingThis ? queueShuffled : _albumShuffle;
    // An album opened without a picture of its own shows its songs', as the
    // tile you came from did.
    final bare = widget.isAlbum && widget.artPath == null && widget.artBytes == null && widget.artUrl == null;
    final albumTrack = widget.useLoadedAlbumTitle
        ? list.firstOrNull
        : bare
        ? list.where((t) => t.artPath != null || t.artBytes != null || t.artUrl != null).firstOrNull ?? list.firstOrNull
        : null;
    final downloadable = offline || widget.isLikedSongs
        ? const <Track>[]
        : _downloadableTracks
              .where((track) => user.downloadedPathForDisplay(track) == null)
              .toList();
    final allSaved =
        sourceTracks.isNotEmpty &&
        (widget.isLikedSongs || sourceTracks.every(user.isLiked));
    final fullAlbumRef = !offline && widget.isAlbum && _future == null
        ? list
              .where(
                (t) =>
                    fullAlbumLoader(context.read<List<OnlineSource>>(), t) !=
                    null,
              )
              .firstOrNull
        : null;
    final saveKey = _saveKey(list);
    final saved = saveKey == null ? null : _saved(user, saveKey);
    // Your own page of an artist, not a list that was saved or made for you.
    final ownArtist = saveKey == null && !widget.generated ? widget.artistName : null;
    final seen = ownArtist == null ? null : _seenArtist(context, ownArtist, list);
    final numbers = seen == null ? '' : _artistNumbers(context, seen);
    final totalDuration = _totalDuration;
    // Lists are tables on wide windows, like Spotify.
    final table = TrackColumns.fits(context);
    final episodes = visible.isNotEmpty && visible.every((t) => t.isPodcast);
    final albumColumn = !widget.isAlbum, dateColumn = widget.isLikedSongs;
    // Some sources say how many songs there are, which is added here anyway.
    final about = widget.subtitle
        .split(' • ')
        .where((part) => loading || !_songCount.hasMatch(part.trim()))
        .join(' • ');
    final page = widget.pageUrl ?? (widget.isAlbum && !loading ? albumLink(list) : null);
    final link = SongLink.share(page);
    // What an Arion code of this page would be.
    final codeKind = widget.artistName != null ? CodeKind.artist : widget.isAlbum ? CodeKind.album : CodeKind.playlist;
    final codeTitle = widget.artistName ?? widget.title;
    final codeSubtitle = widget.artistName != null ? tr('Artist') : widget.isAlbum ? (albumArtists(list) ?? tr('Album')) : tr('Playlist');
    final code = loading || widget.isLikedSongs || widget.generated && widget.artistName == null
        ? null
        : pageCode(codeKind, title: codeTitle, subtitle: codeSubtitle, link: page);
    // An album of your own files, which has no page anywhere: it can be given one.
    final canGoUp = widget.isAlbum && !loading && page == null && archiveUploadsOn(context) && sourceTracks.isNotEmpty &&
        sourceTracks.every((t) => t.isLocal && user.ownLink(t.id) == null && !user.downloadedPaths.contains(t.path));
    _copyLink = link == null
        ? canGoUp
              ? () => shareAlbumUpload(context, sourceTracks, title,
                    code: (link) => pageCode(codeKind, title: codeTitle, subtitle: codeSubtitle, link: link))
              : null
        : () => context.read<SettingsService>().shareArionLinks && code != null
              ? shareText(context, code, copied: tr('Link copied'))
              : shareText(context, link, copied: widget.isAlbum ? tr('Album link copied') : tr('Link copied'));
    // An album's artists are links on their own line: when the page already
    // names them, and when it was opened with only a year (or nothing).
    final lead = widget.isAlbum && !loading ? albumArtists(list) : null;
    var parts = about.split(' • ');
    final by = lead != null && (_bareSubtitle(context, about) || parts.contains(lead)) ? lead : null;
    // A compilation opened from one of its songs came with that song's artist.
    if (widget.isAlbum && !loading && isCompilation(list)) {
      final kept = parts.where((part) => !isGuestOf(part, list)).toList();
      if (kept.length < parts.length || _bareSubtitle(context, about)) parts = [tr('Various Artists'), ...kept];
    }

    // An album or artist with no picture at all can be given one.
    final VoidCallback? addCover;
    String? albumCover;
    if (widget.artistName case final artist?) {
      final none = widget.artPath == null && widget.artBytes == null && widget.artUrl == null &&
          user.coverPath(artistCoverKey(artist)) == null &&
          context.select((ArtistImageService? images) => images?.cachedPathFor(artist)) == null;
      addCover = none && !loading ? () => applyArtistImage(context, artist) : null;
    } else if (widget.isAlbum) {
      albumCover = sourceTracks.map((t) => user.coverPath(t.id)).nonNulls.firstOrNull;
      final none = albumCover == null && widget.artPath == null && widget.artBytes == null && widget.artUrl == null &&
          sourceTracks.every((t) => !hasCover(context, t));
      addCover = none && !loading && sourceTracks.isNotEmpty ? () => applyAlbumCover(context, sourceTracks) : null;
    } else {
      addCover = null;
    }

    // What the page can do besides saving, downloading and playing.
    final inMenu = !widget.isLikedSongs && !widget.generated && widget.artistName == null;
    final actions = <(IconData, String, VoidCallback)>[
      if (playable.isNotEmpty)
        (Icons.queue_music_rounded, tr('Add to queue'), () {
          player.addAllToQueue(playable);
          toast(context, tr('Added {0} to the queue', [songCountText(playable.length)]));
        }),
      // With a search on, only what it found.
      if (sourceTracks.isNotEmpty && (!_view.filtered || _visible.any((t) => t.isPlayable)))
        (
          Icons.playlist_add_rounded,
          _view.filtered ? tr('Add results to playlist') : tr('Add all to playlist'),
          () => showAddToPlaylist(context, _view.filtered ? _visible.where((t) => t.isPlayable).toList() : sourceTracks),
        ),
      if (_copyLink != null) (isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy link'), () => _copyLink?.call()),
      // An artist's page has these in its ⋯ menu.
      if (code != null && (widget.artistName == null || widget.generated))
        (Icons.qr_code_rounded, tr('Arion code'), () => showPageCode(context, code: code, title: codeTitle, subtitle: codeSubtitle)),
      // Your own version of the album only, not the one its source lists.
      if (widget.isAlbum && _future == null && widget.pageUrl == null && list.isNotEmpty)
        (Icons.edit_outlined, tr('Edit album'), () async {
          final before = _albumName;
          final name = await editAlbum(context, _albumName ?? widget.title, [
            for (final t in list) (user.resolveForDisplay(t), user.resolveForDisplay(t).path ?? ''),
          ], onUndo: () {
            if (mounted) setState(() => _albumName = before);
          });
          if (mounted) setState(() => _albumName = name ?? _albumName);
        }),
      if (inMenu && addCover != null) (Icons.add_photo_alternate_outlined, tr('Apply cover image'), addCover),
      if (ownArtist != null && !offline && downloadable.isNotEmpty)
        (Icons.download_rounded, tr('Download all'), () => _downloadAll(downloadable)),
    ];
    _pageActions = actions;
    _listed = list;
    final (albums, playlists) = ownArtist == null || _view.filtered ? (const <Album>[], const <Playlist>[]) : _theirs(context, ownArtist, list);
    // With rows below, the first few songs, as on the online page.
    final folds = (albums.isNotEmpty || playlists.isNotEmpty) && visible.length > 5;
    final shown = folds && !_allSongs ? 5 : visible.length;

    final tools = PlaylistTrackTools(
      view: _view,
      likedSongs: widget.isLikedSongs,
      isAlbum: widget.isAlbum,
      isArtist: widget.artistName != null && !widget.generated,
      dates: dateColumn,
      compact: table,
      inline: table,
      onChanged: (value) => setState(() => _view = value),
    );
    final playRow = PlayRow(
                  playFirst: table && ownArtist == null,
                  smart: widget.isLikedSongs,
                  playing: !_view.sameAs(_played) || playable.isEmpty ? null : _playContext(sourceTracks) ?? _owner,
                  shuffleOn: widget.isAlbum ? albumShuffle : null,
                  onToggleShuffle: widget.isAlbum
                      ? () {
                          setState(() => _albumShuffle = !albumShuffle);
                          if (playingThis) player.toggleQueueShuffle();
                        }
                      : null,
                  onPlay: playable.isEmpty
                      ? null
                      : () {
                          _played = _view;
                          final from = _playContext(sourceTracks);
                          _start(from, () => player.playQueue(
                            playable,
                            // An album's play button plays it in order.
                            shuffled: widget.isAlbum ? albumShuffle : null,
                            from: title,
                            context: from,
                          ));
                        },
                );

    return SongSelection(tracks: visible, child: HideKeyboardOnScroll(child: CustomScrollView(
      slivers: [
        if (ownArtist != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(children: [
                EditableCover(
                  onEdit: addCover,
                  radius: 90,
                  child: ArtistArtwork(name: ownArtist, file: widget.artPath, bytes: widget.artBytes, url: widget.artUrl, tracks: list, size: 180),
                ),
                const SizedBox(height: 16),
                Text(title,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                for (final line in [
                  [...parts, if (!loading) songCountText(list.length), if (totalDuration > Duration.zero) formatDuration(totalDuration)]
                      .where((s) => s.isNotEmpty).join(' • '),
                  numbers,
                ])
                  if (line.isNotEmpty) Text(line, textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (addCover != null) CoverMenu(onEdit: addCover),
                  playRow,
                ]),
                // Their online page is one step on.
                if (!offline && list.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => openArtistOf(context, list.first, named: ownArtist, online: true),
                    icon: const Icon(Icons.person_search_rounded),
                    label: Text(tr('Artist profile')),
                  ),
              ]),
            ),
          )
        else
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Wrap(
              spacing: 24,
              runSpacing: 16,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                widget.cover != null
                    ? widget.cover!
                    : widget.gradient != null
                    ? Container(
                        width: 180,
                        height: 180,
                        decoration: BoxDecoration(
                          gradient: widget.gradient,
                          borderRadius: coverCorners(context, 20),
                        ),
                        child: Icon(widget.icon, size: 72, color: Colors.white),
                      )
                    : widget.artistName != null
                    ? EditableCover(
                        onEdit: addCover,
                        radius: 90,
                        child: ArtistArtwork(
                          name: widget.artistName!,
                          file: widget.artPath,
                          bytes: widget.artBytes,
                          url: widget.artUrl,
                          tracks: list,
                          size: 180,
                        ),
                      )
                    : EditableCover(
                        onEdit: addCover,
                        stillEmpty: () => sourceTracks.every((t) => !hasCover(context, t)),
                        child: FutureBuilder<String?>(
                          future: _largeCover(list, offline),
                          initialData: _largeKnown,
                          builder: (context, large) => large.data == null && large.connectionState == ConnectionState.waiting
                              ? const Artwork(size: 180, radius: 20)
                              : Artwork(
                            track: albumTrack,
                            file: (widget.isAlbum && list.isNotEmpty ? context.watch<UserLibrary>().albumCoverPath(list.first.id) : null) ??
                                albumTrack?.artPath ?? widget.artPath ?? albumCover,
                            bytes: albumTrack?.artBytes ?? widget.artBytes,
                            url: large.data ?? albumTrack?.artUrl ?? widget.artUrl,
                            size: 180,
                            radius: 20,
                            icon: widget.icon,
                          ),
                        ),
                      ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 4),
                      if (by != null)
                        ArtistLinks(
                          artists: by,
                          style: TextStyle(color: scheme.onSurface, fontWeight: FontWeight.w700),
                          onTap: (name) => openArtistOf(context, list.first, named: name),
                        ),
                      Text(
                        [
                          ...parts.where((part) => part != by),
                          if (widget.isAlbum && !loading) ?_shownYear(list, parts),
                          if (!loading) songCountText(list.length),
                          if (totalDuration > Duration.zero)
                            formatDuration(totalDuration),
                        ].where((s) => s.isNotEmpty).join(' • '),
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      if (numbers.isNotEmpty) Text(numbers, style: TextStyle(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (partial)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(widget.isAlbum ? tr('Couldn’t load the full album') : tr('Couldn’t load the whole list')),
            ),
          ),
        // Spotify's action row: actions on the left, shuffle + big round play on the right.
        if (ownArtist != null && table && (list.isNotEmpty || _view.filtered))
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [tools]),
            ),
          ),
        if (ownArtist == null)
        SliverToBoxAdapter(
          child: Padding(
            // One row on a wide window: play at the left, search and sort at the right.
            padding: EdgeInsets.fromLTRB(table ? 20 : 12, 0, table ? 12 : 20, 8),
            child: Row(
              children: [
                if (table) ...[playRow, const SizedBox(width: 12)],
                Expanded(
                  child: Wrap(
                    spacing: 0,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (saveKey != null && sourceTracks.isNotEmpty)
                        IconButton(
                          tooltip: saved != null
                              ? (widget.playlistKey != null
                                    ? tr('Remove from your playlists')
                                    : tr('Remove from your library'))
                              : (widget.playlistKey != null
                                    ? tr('Save to your playlists')
                                    : tr('Save to your library')),
                          icon: Icon(
                            saved != null
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: saved != null ? scheme.primary : null,
                          ),
                          // Not while songs are still arriving: only those would be saved.
                          onPressed: loading ? null : () => _toggleSaved(saveKey, sourceTracks),
                        )
                      else if (sourceTracks.isNotEmpty && !widget.isLikedSongs && !widget.generated)
                        IconButton(
                          tooltip: allSaved
                              ? tr('Saved to your library')
                              : tr('Save all to your library'),
                          icon: Icon(
                            allSaved
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: allSaved ? scheme.primary : null,
                          ),
                          onPressed: () {
                            if (allSaved) {
                              confirmUnlike(context, sourceTracks, message: tr('Removed from your library'));
                            } else {
                              user.likeAll(sourceTracks);
                              toast(
                                context,
                                tr('Saved {0} songs to your library', [
                                  sourceTracks.length,
                                ]),
                              );
                            }
                          },
                        ),
                      if (!offline &&
                          saveKey != null &&
                          _downloadableTracks.isNotEmpty)
                        Builder(
                          builder: (context) {
                            final (done, total) = saved == null
                                ? (0, 0)
                                : user.offlineProgress(saved, forDisplay: true);
                            return DownloadButton(
                              on: saved != null && user.isOffline(saved),
                              done: done,
                              total: total,
                              // As with the heart: only these would be saved.
                              onPressed: loading && saved == null
                                  ? null
                                  : () => _toggleDownload(saveKey, sourceTracks),
                            );
                          },
                        )
                      else if (!offline &&
                          widget.isLikedSongs &&
                          _downloadableTracks.isNotEmpty)
                        Builder(
                          builder: (context) {
                            final on = context.select(
                              (SettingsService s) => s.downloadLiked,
                            );
                            return DownloadButton(
                              on: on,
                              done: _countDownloaded(user),
                              total: _downloadableTracks.length,
                              offTooltip: tr('Download Liked Songs'),
                              onPressed: () => setLikedDownloads(context, !on),
                            );
                          },
                        )
                      else if (!offline &&
                          widget.mixKey != null &&
                          _downloadableTracks.isNotEmpty)
                        Builder(
                          builder: (context) {
                            final mix = user.mix(widget.mixKey!);
                            final (done, total) = mix == null
                                ? (0, 0)
                                : user.offlineProgress(mix, forDisplay: true);
                            return DownloadButton(
                              on: mix != null && user.isOffline(mix),
                              done: done,
                              total: total,
                              onPressed: () => _toggleMixDownload(
                                  widget.mixKey!, sourceTracks),
                            );
                          },
                        )
                      else if (!offline && downloadable.isNotEmpty)
                        IconButton(
                          tooltip: tr('Download all'),
                          icon: const Icon(Icons.download_rounded),
                          onPressed: () => _downloadAll(downloadable),
                        ),
                      // A page with a heart and a download button keeps the rest
                      // behind ⋯; the others have too few buttons for that.
                      if (inMenu) ...[
                        if (actions.isNotEmpty)
                          IconButton(
                            tooltip: tr('More options for {0}', [title]),
                            icon: const Icon(Icons.more_horiz_rounded),
                            onPressed: () => showActionsMenu(
                              context,
                              actions,
                              leading: Artwork(
                                track: albumTrack,
                                file: albumTrack?.artPath ?? widget.artPath ?? albumCover,
                                bytes: albumTrack?.artBytes ?? widget.artBytes,
                                url: albumTrack?.artUrl ?? widget.artUrl,
                                size: 48,
                                radius: 6,
                                icon: widget.icon,
                              ),
                              title: title,
                              subtitle: [?by, songCountText(list.length)].join(' • '),
                            ),
                          ),
                      ] else
                        for (final (icon, label, run) in actions) IconButton(tooltip: label, icon: Icon(icon), onPressed: run),
                      if (fullAlbumRef != null)
                        TextButton.icon(
                          onPressed: () => _loadFullAlbum(fullAlbumRef),
                          icon: const Icon(Icons.library_add_rounded),
                          label: Text(tr('Show full album')),
                        ),
                      if (addCover != null && !inMenu) CoverMenu(onEdit: addCover),
                    ],
                  ),
                ),
                if (!table)
                  playRow
                else if (list.isNotEmpty || _view.filtered)
                  tools,
              ],
            ),
          ),
        ),
        if (!table && (list.isNotEmpty || _view.filtered))
          SliverToBoxAdapter(
            child: tools,
          ),
        if (visible.isEmpty && !loading)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                tr(_view.filtered ? 'No matching songs' : 'Nothing here yet'),
              ),
            ),
          ),
        if (table && !episodes && visible.isNotEmpty)
          SliverToBoxAdapter(
            child: TrackTableHeader(
              view: _view,
              album: albumColumn,
              dates: dateColumn,
              onChanged: (value) => setState(() => _view = value),
            ),
          ),
        WhenSettled(
          builder: (context, settled) => SliverList.builder(
            itemCount: settled ? shown : 0,
            itemBuilder: (context, i) {
              final track = visible[i];
              void play() {
                final from = _playContext(sourceTracks);
                _start(from, () => player.playQueue(
                    visible,
                    start: i,
                    shuffled: widget.isAlbum ? albumShuffle : null,
                    from: title,
                    context: from,
                  ));
              }

              // A podcast is listed as one: what's left, played, save.
              if (episodes) {
                return EpisodeTile.saved(track: track, withShow: false, onPlay: !offline && !track.isPlayable ? null : play);
              }
              return TrackTile(
                track: track,
                showAlbum: !widget.isAlbum,
                columns: table
                    ? TrackColumns(
                        number: i + 1,
                        added: dateColumn ? context.read<UserLibrary>().likedAt(track) : null,
                        album: albumColumn,
                        dates: dateColumn,
                      )
                    : null,
                onTap: !offline && !track.isPlayable ? null : play,
              );
            },
          ),
        ),
        if (folds)
          SliverToBoxAdapter(
            child: Center(
              child: TextButton(
                onPressed: () => setState(() => _allSongs = !_allSongs),
                child: Text(_allSongs ? tr('Show less') : tr('See more')),
              ),
            ),
          ),
        if (albums.isNotEmpty || playlists.isNotEmpty)
          SliverToBoxAdapter(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _theirRows(context, albums, playlists)),
          ),
        if (loading)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 12),
                  // Some sources (the KHInsider mirror) fetch an album on demand the first time.
                  Text(
                    tr('Loading songs…'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (widget.isAlbum && !loading && !offline && !episodes && (context.watch<SettingsService?>()?.albumDetails ?? false))
          SliverToBoxAdapter(child: AlbumFooter(album: title, tracks: playable)),
        if (widget.isAlbum && !loading && !offline && !episodes) SliverToBoxAdapter(child: AlbumExtras(tracks: playable)),
        if (seen != null && !offline && !loading) SliverToBoxAdapter(child: _artistFans(context, seen)),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    )));
  }
}
