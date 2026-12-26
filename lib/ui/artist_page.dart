import 'widgets/copyable.dart';
import 'widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'cover_dialog.dart';
import 'widgets/editable_cover.dart';
import '../services/artist_shuffle.dart';
import '../sources/bandcamp.dart';
import '../services/page_share.dart';
import '../services/user_library.dart';
import '../services/artist_images.dart';
import '../services/artist_names.dart';
import '../services/artist_profile.dart';
import 'artist_about.dart';
import '../core/errors.dart';
import '../core/track.dart';
import '../services/library.dart';
import '../services/player.dart';
import '../sources/source.dart';
import '../sources/soundcloud.dart';
import '../services/settings.dart';
import '../sources/youtube_music.dart';
import 'collection_page.dart';
import 'widgets/artist_links.dart';
import 'widgets/artist_menu.dart';
import 'widgets/artwork.dart';
import 'widgets/track_actions.dart' show toast, PlayRow, openArtistOf;
import 'widgets/mini_player.dart';
import 'widgets/open_once.dart';
import 'widgets/result_cards.dart';
import 'widgets/song_selection.dart';
import 'widgets/track_tile.dart';
import '../l10n/tr.dart';

typedef _Fans = ({List<OnlineResult> cards, OnlineSource? source, List<({String name, String? picture})> names});

/// An online artist: popular songs plus albums, singles and playlists.
class ArtistPage extends StatefulWidget {
  const ArtistPage({super.key, required this.artist, required this.source});
  final OnlineResult artist;
  final OnlineSource source;

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  late Future<ArtistPageData> _future = widget.source.artist(widget.artist);

  /// Deezer's, whatever the source: each counts something else, or nothing.
  late Future<int?> _followers = _countFollowers();

  /// YouTube Music's numbers: the page's own there, else looked up by name.
  late Future<Audience?> _audience = _countAudience();

  Future<Audience?> _countAudience() async {
    if (widget.source is YouTubeMusicSource) return (await _future).audience;
    final youtube = context.read<List<OnlineSource>?>()?.whereType<YouTubeMusicSource>().firstOrNull;
    final ask = context.read<SettingsService?>()?.sourceEnabled('youtube') ?? false;
    return ask ? youtube?.audience(widget.artist.title) : null;
  }
  /// JioSaavn's own word on a page from JioSaavn.
  late Future<SaavnProfile?> _saavn = _ownSaavn();

  Future<SaavnProfile?> _ownSaavn() async =>
      widget.source.id == 'saavn' ? SaavnProfiles.shared.of(widget.artist.title, id: widget.artist.catalogId ?? widget.artist.collectionId) : null;

  late Future<_Fans> _related = _findRelated();

  S? _source<S extends OnlineSource>() => context.read<List<OnlineSource>?>()?.whereType<S>().firstOrNull;

  /// "Fans also like": the source's own, else YouTube Music's, SoundCloud's,
  /// JioSaavn's and last Deezer's.
  Future<_Fans> _findRelated() async {
    final settings = context.read<SettingsService?>();
    final youtube = _source<YouTubeMusicSource>(), soundcloud = _source<SoundCloudSource>();
    final saavn = context.read<List<OnlineSource>?>()?.where((s) => s.id == 'saavn').firstOrNull;
    bool enabled(String id) => settings?.sourceEnabled(id) ?? false;
    final name = widget.artist.title;
    try {
      var own = (await _future).fans;
      if (own.isEmpty) own = (await _saavn)?.similar ?? const [];
      if (own.isNotEmpty) return (cards: own, source: widget.source, names: const <({String name, String? picture})>[]);
      final audience = await _audience.catchError((Object _) => null);
      if (audience != null && audience.fans.isNotEmpty) {
        return (cards: audience.fans, source: youtube ?? widget.source, names: const <({String name, String? picture})>[]);
      }
      if (enabled('soundcloud') && soundcloud != null && widget.source is! SoundCloudSource) {
        final found = await soundcloud.related(name);
        if (found.isNotEmpty) return (cards: found, source: soundcloud, names: const <({String name, String? picture})>[]);
      }
      if (settings?.moreSimilarArtists ?? false) {
        if (enabled('saavn') && saavn != null && widget.source.id != 'saavn') {
          final found = (await SaavnProfiles.shared.of(name))?.similar ?? const [];
          if (found.isNotEmpty) return (cards: found, source: saavn, names: const <({String name, String? picture})>[]);
        }
        final names = await ArtistNames.shared?.related(name) ?? const [];
        if (names.isNotEmpty) return (cards: const <OnlineResult>[], source: null, names: names);
      }
    } catch (e) {
      logError('Could not look for similar artists', e);
    }
    return (cards: const <OnlineResult>[], source: null, names: const <({String name, String? picture})>[]);
  }

  Widget _fans() => FutureBuilder<_Fans>(
    future: _related,
    builder: (context, snapshot) {
      final found = snapshot.data;
      if (found == null || found.cards.isEmpty && found.names.isEmpty) return const SizedBox.shrink();
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _heading(tr('Fans also like')),
        CardRow(children: [
          for (final r in found.cards) ArtistCard(result: r, source: found.source!),
          // Deezer has no page here: found by name, this page's source first.
          for (final a in found.names)
            ArtistCard(
              result: OnlineResult(title: a.name, subtitle: 'Artist', kind: ResultKind.artist, artUrl: a.picture),
              source: widget.source,
              onTap: () => openArtistOf(
                context,
                Track(id: '', title: '', artist: a.name, album: '', origin: TrackOrigin.values.asNameMap()[widget.source.id] ?? TrackOrigin.youtube, uri: ''),
                named: a.name,
              ),
            ),
        ]),
      ]);
    },
  );

  bool _allSongs = false;

  /// What has loaded, for the menu.
  ArtistPageData? _data;

  /// The page's own count, else Deezer's, else the one of their verified
  /// SoundCloud account.
  Future<int?> _countFollowers() async {
    final soundcloud = _source<SoundCloudSource>();
    final ask = context.read<SettingsService?>()?.sourceEnabled('soundcloud') ?? false;
    try {
      final data = await _future;
      final own = data.followers ?? (await _saavn)?.followers;
      if (own != null) return own;
      // YouTube's own count (it says subscribers) is shown in their place.
      if (data.audience?.subscribers != null) return null;
    } catch (_) {
      // The page says what went wrong.
    }
    final name = widget.artist.title;
    return await ArtistNames.shared?.followers(name) ?? (ask ? await soundcloud?.followers(name) : null);
  }

  @override
  Widget build(BuildContext context) {
    final menu = ArtistMenu(
      name: widget.artist.title,
      link: artistLink(widget.artist, widget.source.id),
      songs: () async => (await _future).topSongs,
      links: () => _data?.links ?? const [],
      about: () => showArtistAbout(context, name: widget.artist.title, source: widget.source, page: _future, saavn: _saavn),
      members: () => _data?.members ?? const [],
      openMember: (member) => openOnce(Navigator.of(context), artistPageKey(member.title), (_) => ArtistPage(artist: member, source: widget.source)),
      station: switch (widget.source) {
        final SoundCloudSource source => () => source.accountStation(widget.artist.collectionId ?? ''),
        _ => null,
      },
      support: () => _data?.support?.url,
      merch: () {
        final source = widget.source;
        if (source is YouTubeMusicSource) return () => source.shop(widget.artist.title);
        final shop = _data?.merch;
        return shop == null ? null : () async => shop;
      },
    );
    return Copyable(onCopy: () => () => menu.copy(context), child: Reloadable(onReload: () => setState(() {
      _future = widget.source.artist(widget.artist);
      _saavn = _ownSaavn();
      _followers = _countFollowers();
      _audience = _countAudience();
      _related = _findRelated();
    }), child: Scaffold(
      appBar: AppBar(actions: [
        menu,
      ]),
      bottomNavigationBar: const MiniPlayer(),
      body: FutureBuilder<ArtistPageData>(
        future: _future,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text(tr('Could not load: {0}', [friendlyError(snap.error!)])));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          return _body(context, _data = snap.data!);
        },
      ),
    )));
  }

  Widget _heading(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(s, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      );

  /// Your liked songs by this artist, like Spotify's "You liked" row.
  List<Track> _likedBy(LibraryService library) =>
      [for (final t in library.likedForView) if (!t.isPodcast && credits(t.artist, widget.artist.title)) t];

  Widget _youLiked(BuildContext context, String? image, {List<Track> tracks = const [], String? albumCoverUrl}) {
    final name = widget.artist.title;
    final count = context.select((LibraryService? library) => library == null ? 0 : _likedBy(library).length);
    if (count == 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: ListTile(
        // The compact theme gives a leading widget 48 px of height: an oval, not a circle.
        leading: SizedBox(
          width: 56,
          child: OverflowBox(
          minWidth: 56,
          maxWidth: 56,
          minHeight: 56,
          maxHeight: 56,
          child: SizedBox(
            width: 56,
            height: 56,
            child: Stack(clipBehavior: Clip.none, children: [
            if (image == null)
              ArtistArtwork(name: name, tracks: tracks, albumCoverUrl: albumCoverUrl, size: 56)
            else
              ClipOval(child: Artwork(url: image, size: 56, radius: 0, icon: Icons.person_rounded)),
            // Ringed in the page's colour, so it stands clear of any photo.
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.surface, width: 3),
                ),
                child: Icon(Icons.favorite_rounded, size: 12, color: scheme.onPrimary),
              ),
            ),
          ]),
          ),
          ),
        ),
        title: Text(tr('You liked')),
        subtitle: Text('${songCountText(count)} • $name'),
        onTap: () => openOnce(
          Navigator.of(context),
          'liked-by:$name',
          // Follows along when a song is unliked on that page.
          (_) => Consumer<LibraryService>(
            builder: (context, library, _) => CollectionPage(
              title: tr('You liked'),
              subtitle: name,
              tracks: _likedBy(library),
              artistName: name,
              artUrl: image,
              icon: Icons.person_rounded,
              generated: true,
            ),
          ),
        ),
      ),
    );
  }

  /// Bandcamp's artist pages list releases, no songs.
  bool _releasesOnly(ArtistPageData data) => widget.source is BandcampSource && data.topSongs.isEmpty && data.collections.isNotEmpty;

  /// Plays the popular songs at once; shuffled, the artist's others are mixed
  /// in as they are read.
  Future<void> _play(List<Track> songs, ArtistPageData data) async {
    final player = context.read<PlayerService>();
    var first = songs;
    if (first.isEmpty) {
      // Anything else you start while the release is read stays.
      final asked = (player.playRequests, player.queueSerial);
      try {
        first = await widget.source.moreByArtist(widget.artist, data).firstWhere((found) => found.isNotEmpty, orElse: () => const []);
      } catch (e) {
        if (mounted) toast(context, tr('Could not load: {0}', [friendlyError(e)]));
      }
      if (first.isEmpty || !mounted || asked != (player.playRequests, player.queueSerial)) return;
    }
    if (_playArtist(first) && (player.shuffleSetting || songs.isEmpty)) {
      mixInArtist(player, widget.source, widget.artist, data).ignore();
    }
  }

  /// Plays [songs] as this artist's; false when none of them could be, and the
  /// queue is as it was.
  bool _playArtist(List<Track> songs, {int? start}) {
    final player = context.read<PlayerService>();
    final before = player.queueSerial;
    // The queue is replaced at once; only opening the song takes time.
    player.playQueue(songs, start: start, from: widget.artist.title).ignore();
    if (player.queueSerial == before) return false;
    player.queueOwner = artistQueue(widget.source, widget.artist);
    return true;
  }

  Widget _body(BuildContext context, ArtistPageData data) {
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final songs = data.topSongs.where((t) => t.isPlayable).toList();
    final shown = _allSongs ? songs : songs.take(5).toList();
    final byType = <String, List<OnlineResult>>{};
    for (final c in data.collections) {
      byType.putIfAbsent(c.collectionType, () => []).add(c);
    }
    final name = widget.artist.title;
    // The artist's YouTube Music photo, as on your own artist page, goes before
    // the source's picture: some sources send a stand-in where they have none.
    final photo = context.select((ArtistImageService? images) => images?.cachedPathFor(name));
    if (photo == null) context.read<ArtistImageService?>()?.pathFor(name);
    final image = photo != null ? null : data.image ?? widget.artist.artUrl;
    final albumCoverUrl = byType['album']?.map((album) => album.artUrl).nonNulls.firstOrNull;
    // No picture from anywhere: you can give one.
    final none = image == null &&
        context.select((UserLibrary? user) => user?.coverPath(artistCoverKey(name))) == null &&
        context.select((ArtistImageService? images) => images?.cachedPathFor(name)) == null;
    final VoidCallback? addCover = none ? () => applyArtistImage(context, name) : null;
    final portrait = ArtistArtwork(
      name: name,
      tracks: data.topSongs,
      albumCoverUrl: albumCoverUrl,
      size: 180,
    );
    return SongSelection(tracks: songs, child: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Center(
        child: image == null
            ? EditableCover(onEdit: addCover, radius: 90, child: portrait)
            : ClipOval(child: Artwork(url: image, size: 180, radius: 0, fallback: portrait)),
      ),
      const SizedBox(height: 16),
      Text(widget.artist.title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: FutureBuilder<int?>(
          future: _followers,
          builder: (context, snap) => FutureBuilder<Audience?>(
            future: _audience,
            builder: (context, audience) {
              final n = snap.data;
              final monthly = audience.data?.monthly;
              // Followers where known, else YouTube's, else the
              // source's own line; none of them before the count has answered.
              final waiting = snap.connectionState == ConnectionState.waiting;
              final count = n != null
                  ? followerCountText(n)
                  : waiting
                  ? null
                  : audience.data?.subscribers != null
                  ? tr('{0} followers', [audience.data!.subscribers])
                  : data.subtitle;
              return Text(
                [
                  if (count == null || !count.startsWith(tr('Artist'))) tr('Artist'),
                  if (monthly != null) tr('{0} monthly listeners', [monthly]),
                  if (count != null && count.isNotEmpty) count,
                ].join(' • '),
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              );
            },
          ),
        ),
      ),
      if (songs.isNotEmpty || addCover != null || _releasesOnly(data)) ...[
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (addCover != null) CoverMenu(onEdit: addCover),
            if (songs.isNotEmpty || _releasesOnly(data))
              PlayRow(
                onPlay: () => _play(songs, data),
                onToggleShuffle: () {
                  player.toggleShuffleSetting();
                  // Switched on while these play: the rest joins them.
                  if (player.shuffleSetting && player.queueOwner == artistQueue(widget.source, widget.artist)) {
                    mixInArtist(player, widget.source, widget.artist, data).ignore();
                  }
                },
              ),
          ],
        ),
      ],
      _youLiked(context, image, tracks: data.topSongs, albumCoverUrl: albumCoverUrl),
      if (songs.isNotEmpty) ...[
        _heading(tr('Popular')),
        for (final t in shown) TrackTile(track: t, onTap: () => _playArtist(songs, start: songs.indexOf(t))),
        if (songs.length > 5)
          Center(
            child: TextButton(
              onPressed: () => setState(() => _allSongs = !_allSongs),
              child: Text(_allSongs ? tr('Show less') : tr('See more')),
            ),
          ),
      ],
      for (final (type, label) in [('album', 'Albums'), ('playlist', 'Playlists')])
        if (byType[type] case final list? when list.isNotEmpty) ...[
          _heading(tr(label)),
          CardRow(children: [
            for (final r in list) CollectionCard(result: r, source: widget.source, showSource: false),
          ]),
        ],
      _fans(),
    ]));
  }
}
