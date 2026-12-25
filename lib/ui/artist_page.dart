import 'widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'cover_dialog.dart';
import 'widgets/editable_cover.dart';
import '../services/page_share.dart';
import '../services/user_library.dart';
import '../services/artist_images.dart';
import '../services/artist_names.dart';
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
import 'widgets/track_actions.dart' show PlayRow;
import 'widgets/mini_player.dart';
import 'widgets/open_once.dart';
import 'widgets/result_cards.dart';
import 'widgets/song_selection.dart';
import 'widgets/track_tile.dart';
import '../l10n/tr.dart';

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
  /// SoundCloud's related artists, for a page neither it nor YouTube Music
  /// named any for.
  late Future<List<OnlineResult>> _related = _findRelated();

  Future<List<OnlineResult>> _findRelated() async {
    final soundcloud = context.read<List<OnlineSource>?>()?.whereType<SoundCloudSource>().firstOrNull;
    final ask = context.read<SettingsService?>()?.sourceEnabled('soundcloud') ?? false;
    if (!ask || soundcloud == null || widget.source is SoundCloudSource) return const [];
    if ((await _future).fans.isNotEmpty) return const [];
    if ((await _audience)?.fans.isNotEmpty ?? false) return const [];
    return soundcloud.related(widget.artist.title);
  }

  /// "Fans also like": the source's own, else YouTube Music's, else SoundCloud's.
  Widget _fans(ArtistPageData data) {
    final sources = context.read<List<OnlineSource>?>();
    return FutureBuilder<Audience?>(
      future: _audience,
      builder: (context, audience) => FutureBuilder<List<OnlineResult>>(
        future: _related,
        builder: (context, related) {
          final (List<OnlineResult> fans, OnlineSource? source) = data.fans.isNotEmpty
              ? (data.fans, widget.source)
              : (audience.data?.fans.isNotEmpty ?? false)
              ? (audience.data!.fans, sources?.whereType<YouTubeMusicSource>().firstOrNull ?? widget.source)
              : (related.data ?? const [], sources?.whereType<SoundCloudSource>().firstOrNull);
          if (fans.isEmpty || source == null) return const SizedBox.shrink();
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _heading(tr('Fans also like')),
            CardRow(children: [for (final r in fans) ArtistCard(result: r, source: source)]),
          ]);
        },
      ),
    );
  }

  bool _allSongs = false;

  /// What has loaded, for the menu.
  ArtistPageData? _data;

  /// Deezer's count, else the one of their verified SoundCloud account.
  Future<int?> _countFollowers() async {
    final name = widget.artist.title;
    final soundcloud = context.read<List<OnlineSource>?>()?.whereType<SoundCloudSource>().firstOrNull;
    final ask = context.read<SettingsService?>()?.sourceEnabled('soundcloud') ?? false;
    return await ArtistNames.shared?.followers(name) ?? (ask ? await soundcloud?.followers(name) : null);
  }

  @override
  Widget build(BuildContext context) {
    return Reloadable(onReload: () => setState(() {
      _future = widget.source.artist(widget.artist);
      _followers = _countFollowers();
      _audience = _countAudience();
      _related = _findRelated();
    }), child: Scaffold(
      appBar: AppBar(actions: [
        ArtistMenu(
          name: widget.artist.title,
          link: artistLink(widget.artist, widget.source.id),
          songs: () async => (await _future).topSongs,
          links: () => _data?.links ?? const [],
          station: switch (widget.source) {
            final SoundCloudSource source => () => source.accountStation(widget.artist.collectionId ?? ''),
            _ => null,
          },
          merch: () {
            final source = widget.source;
            if (source is YouTubeMusicSource) return () => source.shop(widget.artist.title);
            final shop = _data?.merch;
            return shop == null ? null : () async => shop;
          },
        ),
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
    ));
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
              // Followers where known, else YouTube's subscribers, else the
              // source's own line; none of them before the count has answered.
              final waiting = snap.connectionState == ConnectionState.waiting;
              final count = n != null
                  ? followerCountText(n)
                  : waiting
                  ? null
                  : audience.data?.subscribers != null
                  ? tr('{0} subscribers', [audience.data!.subscribers])
                  : data.subtitle;
              return Text(
                [
                  if (count == null || !count.startsWith(tr('Artist'))) tr('Artist'),
                  if (monthly != null) tr('{0} monthly audience', [monthly]),
                  if (count != null && count.isNotEmpty) count,
                ].join(' • '),
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              );
            },
          ),
        ),
      ),
      if (songs.isNotEmpty || addCover != null) ...[
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (addCover != null) CoverMenu(onEdit: addCover),
            if (songs.isNotEmpty) PlayRow(onPlay: () => player.playQueue(songs, from: widget.artist.title)),
          ],
        ),
      ],
      _youLiked(context, image, tracks: data.topSongs, albumCoverUrl: albumCoverUrl),
      if (songs.isNotEmpty) ...[
        _heading(tr('Popular')),
        for (final t in shown) TrackTile(track: t, onTap: () => player.playQueue(songs, start: songs.indexOf(t), from: widget.artist.title)),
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
      _fans(data),
    ]));
  }
}
