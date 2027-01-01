import 'dart:async';
import 'widgets/copyable.dart';
import 'widgets/pointer_popup.dart';
import 'widgets/load_failed.dart';
import 'widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'cover_dialog.dart';
import 'widgets/editable_cover.dart';
import '../services/artist_shuffle.dart';
import '../sources/musify.dart';
import '../sources/audius.dart';
import '../sources/bandcamp.dart';
import '../services/page_share.dart';
import '../services/user_library.dart';
import '../services/artist_images.dart';
import '../services/artist_memory.dart';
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

  /// The follower counts found for this artist, by who counted. YouTube's
  /// comes with [_audience].
  late Future<Map<String, int>> _followers = _countFollowers();

  /// YouTube Music's numbers: the page's own there, else looked up by name.
  late Future<Audience?> _audience = _countAudience();

  Future<Audience?> _countAudience() async {
    if (widget.source is YouTubeMusicSource) return (await _future).audience;
    final youtube = context.read<List<OnlineSource>?>()?.whereType<YouTubeMusicSource>().firstOrNull;
    final ask = context.read<SettingsService?>()?.sourceEnabled('youtube') ?? false;
    final saved = await _saved;
    if (saved != null) return (monthly: saved.monthly, subscribers: saved.subscribers, fans: const <OnlineResult>[]);
    return ask ? youtube?.audience(widget.artist.title) : null;
  }

  /// The numbers kept from an earlier visit, so they aren't asked for again.
  /// Reloading the page asks anew.
  late Future<ArtistTally?> _saved = _findSaved();
  bool _askAnew = false;

  /// What a full look-up asks, with the settings as they are.
  Set<String> _wanted() {
    final settings = context.read<SettingsService?>();
    return {
      (settings?.combineFollowers ?? true) ? 'combined' : 'single',
      if (ArtistNames.shared != null) 'deezer',
      for (final id in ['saavn', 'soundcloud', 'audius', 'youtube'])
        if (settings?.sourceEnabled(id) ?? false) id,
    };
  }

  Future<ArtistTally?> _findSaved() async {
    if (_askAnew) return null;
    final wanted = _wanted();
    try {
      final data = await _future;
      return ArtistMemory.shared?.tally(widget.source.id, widget.artist, _titles(data), wanted);
    } catch (_) {
      return null;
    }
  }

  /// Keeps the numbers once every place asked has answered.
  Future<void> _keep(Set<String> asked, Map<String, int> counts) async {
    try {
      final data = await _future;
      final audience = await _audience;
      ArtistMemory.shared?.keepTally(widget.source.id, widget.artist, _titles(data),
          ArtistTally(asked: asked, counts: counts, monthly: audience?.monthly, subscribers: audience?.subscribers));
    } catch (_) {
      // Asked again next time.
    }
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
      if (mounted) {
        final carried = _carried(await _future);
        final from = _sourceById(carried.fansFrom);
        if (from != null) return (cards: carried.fans, source: from, names: const <({String name, String? picture})>[]);
      }
      final audience = await _audience.catchError((Object _) => null);
      if (audience != null && audience.fans.isNotEmpty) {
        if (youtube != null) _rememberFallback(youtube.id, ArtistFacts(fans: audience.fans));
        return (cards: audience.fans, source: youtube ?? widget.source, names: const <({String name, String? picture})>[]);
      }
      if (enabled('soundcloud') && soundcloud != null && widget.source is! SoundCloudSource) {
        final found = await soundcloud.related(name);
        if (found.isNotEmpty) {
          _rememberFallback(soundcloud.id, ArtistFacts(fans: found));
          return (cards: found, source: soundcloud, names: const <({String name, String? picture})>[]);
        }
      }
      if (settings?.moreSimilarArtists ?? false) {
        if (enabled('saavn') && saavn != null && widget.source.id != 'saavn') {
          final found = (await SaavnProfiles.shared.of(name))?.similar ?? const [];
          if (found.isNotEmpty) {
            _rememberFallback('saavn', ArtistFacts(fans: found));
            return (cards: found, source: saavn, names: const <({String name, String? picture})>[]);
          }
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
  /// Everyone who counts is asked: the page's own source for its own number,
  /// the others you use by the artist's name, and Deezer.
  Future<Map<String, int>> _countFollowers() async {
    final settings = context.read<SettingsService?>();
    final soundcloud = _source<SoundCloudSource>(), audius = _source<AudiusSource>();
    bool enabled(String id) => settings?.sourceEnabled(id) ?? false;
    final name = widget.artist.title;
    final wanted = _wanted();
    int? own;
    String? youtubes;
    try {
      final data = await _future;
      own = data.followers;
      youtubes = data.audience?.subscribers;
    } catch (_) {
      // The page says what went wrong.
    }
    var failed = false;
    Future<(String, int?)> ask(String from, Future<int?> Function() count) async {
      try {
        return (from, await count().timeout(const Duration(seconds: 10)));
      } catch (_) {
        failed = true;
        return (from, null);
      }
    }

    final saved = await _saved;

    if (!(settings?.combineFollowers ?? true)) {
      // One count: the page's own, else Deezer's, else SoundCloud's. Only
      // what was looked up is kept: a page's own count is its alone.
      own ??= widget.source.id == 'saavn' ? (await _saavn)?.followers : null;
      // YouTube's own, written short, is shown in their place.
      if (own != null || youtubes != null) {
        if (saved == null) unawaited(_keep(wanted, const {}));
        return {widget.source.id: ?own};
      }
      if (saved != null && saved.asked.contains('fallback')) return saved.counts;
      var (from, n) = await ask('deezer', () async => ArtistNames.shared?.followers(name));
      if (n == null && enabled('soundcloud')) (from, n) = await ask('soundcloud', () async => soundcloud?.followers(name));
      final one = {from: ?n};
      if (!failed) unawaited(_keep({...wanted, 'fallback'}, one));
      return one;
    }
    if (saved != null) return {...saved.counts, widget.source.id: ?own};

    final found = await Future.wait([
      if (widget.source.id == 'saavn')
        ask('saavn', () async => (await SaavnProfiles.shared.lookUp(name, id: widget.artist.catalogId ?? widget.artist.collectionId))?.followers)
      else if (enabled('saavn'))
        ask('saavn', () async => (await SaavnProfiles.shared.lookUp(name))?.followers),
      if (ArtistNames.shared case final deezer?) ask('deezer', () => deezer.followers(name)),
      if (soundcloud != null && enabled('soundcloud') && !(own != null && widget.source.id == 'soundcloud')) ask('soundcloud', () => soundcloud.followers(name)),
      if (audius != null && enabled('audius') && !(own != null && widget.source.id == 'audius')) ask('audius', () => audius.followers(name)),
    ]);
    final counts = {
      for (final (from, count) in found) from: ?count,
      widget.source.id: ?own,
    };
    if (!failed) unawaited(_keep(wanted, counts));
    return counts;
  }

  OnlineSource? _sourceById(String? id) => context.read<List<OnlineSource>?>()?.where((s) => s.id == id).firstOrNull;

  static List<String> _titles(ArtistPageData data) => [for (final t in data.topSongs) t.title, for (final c in data.collections) c.title];

  /// What other sources' pages told about this artist.
  CarriedFacts _carried(ArtistPageData? data) {
    final memory = ArtistMemory.shared;
    if (memory == null || data == null) return const CarriedFacts();
    final sources = context.read<List<OnlineSource>?>() ?? const <OnlineSource>[];
    final order = context.read<SettingsService?>()?.inSourceOrder(sources, (s) => s.id) ?? sources;
    return memory.carried(widget.artist.title, _titles(data), source: widget.source.id, page: widget.artist, order: [for (final s in order) s.id]);
  }

  /// The page whose facts have been noted, so each load is noted once.
  ArtistPageData? _noted;

  /// Keeps what this page loads anyway for the other sources' pages. Nothing
  /// is asked for because of it.
  void _remember(ArtistPageData data) {
    final memory = ArtistMemory.shared;
    if (memory == null || identical(_noted, data)) return;
    _noted = data;
    final source = widget.source.id, page = widget.artist, titles = _titles(data);
    void note(ArtistFacts facts) => memory.note(source, page, titles, facts);
    final subscribers = ArtistMemory.parseCount(data.audience?.subscribers);
    note(ArtistFacts(
      merch: data.merch,
      support: data.support?.url,
      about: data.about,
      links: data.links,
      members: data.members,
      fans: data.fans.isNotEmpty ? data.fans : data.audience?.fans ?? const [],
      monthly: data.audience?.monthly,
      counts: {source: ?data.followers, 'youtube': ?subscribers},
    ));
    _saavn.then((profile) {
      if (profile != null) note(ArtistFacts(about: profile.about, links: profile.links, fans: profile.similar, counts: {'saavn': ?profile.followers}));
    }).ignore();
    _followers.then((found) {
      if (found.isNotEmpty) note(ArtistFacts(counts: found));
    }).ignore();
    _audience.then((audience) {
      if (audience != null) note(ArtistFacts(monthly: audience.monthly, counts: {'youtube': ?ArtistMemory.parseCount(audience.subscribers)}));
    }).ignore();
  }

  /// What [from] told where this page had nothing of its own.
  void _rememberFallback(String from, ArtistFacts facts) {
    final data = _data;
    if (data != null) ArtistMemory.shared?.noteFallback(from, widget.source.id, widget.artist, _titles(data), facts);
  }

  /// JioSaavn's profile of this page, once it has answered.
  SaavnProfile? _profile;

  void _reload() => setState(() {
    ArtistNames.shared?.forgetFollowers(widget.artist.title);
    SaavnProfiles.shared.forget();
    _future = widget.source.artist(widget.artist);
    _saavn = _ownSaavn();
    _askAnew = true;
    _saved = _findSaved();
    _followers = _countFollowers();
    _audience = _countAudience();
    _related = _findRelated();
    _noted = null;
    _profile = null;
  });

  @override
  Widget build(BuildContext context) {
    final menu = ArtistMenu(
      name: widget.artist.title,
      link: artistLink(widget.artist, widget.source.id),
      songs: () async => (await _future).topSongs,
      links: () => mergedLinks(_profile?.links ?? _data?.links ?? const [], _carried(_data).links),
      about: () => showArtistAbout(context, name: widget.artist.title, source: widget.source, page: _future, saavn: _saavn, carried: _carried(_data),
          found: (from, text) => _rememberFallback(from, ArtistFacts(about: text))),
      members: () => switch (_data?.members) { final own? when own.isNotEmpty => own, _ => _carried(_data).members },
      // Members' pages are Musify's, whatever page lists them.
      openMember: (member) => openOnce(Navigator.of(context), artistPageKey(member.title), (_) => ArtistPage(artist: member, source: _sourceById('musify') ?? widget.source)),
      memberOf: () => _carried(_data).memberOf,
      openBand: (source, band) {
        if (_sourceById(source) case final from?) openOnce(Navigator.of(context), artistPageKey(band.title), (_) => ArtistPage(artist: band, source: from));
      },
      station: switch (widget.source) {
        final SoundCloudSource source => () => source.accountStation(widget.artist.collectionId ?? ''),
        _ => null,
      },
      support: () => _data?.support?.url ?? _carried(_data).support,
      merch: () {
        final source = widget.source;
        final seen = _carried(_data).merch;
        if (source is YouTubeMusicSource) {
          final name = widget.artist.title, page = widget.artist, data = _data;
          return () async {
            try {
              final shop = await source.shop(name);
              if (shop != null && data != null) ArtistMemory.shared?.note(source.id, page, _titles(data), ArtistFacts(merch: shop));
              return shop ?? seen;
            } catch (_) {
              if (seen != null) return seen;
              rethrow;
            }
          };
        }
        final shop = _data?.merch ?? seen;
        return shop == null ? null : () async => shop;
      },
    );
    return Copyable(onCopy: () => () => menu.copy(context), child: Reloadable(onReload: _reload, child: Scaffold(
      appBar: AppBar(actions: [
        menu,
      ]),
      bottomNavigationBar: const MiniPlayer(),
      body: FutureBuilder<ArtistPageData>(
        future: _future,
        builder: (context, snap) {
          if (snap.hasError && snap.connectionState == ConnectionState.done) return LoadFailed.of(snap.error!, onRetry: _reload);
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
  /// The same list until your likes change.
  List<Track> _likedBy(LibraryService library) {
    final liked = library.likedForView, names = Track.namesKnown;
    if (_likedHere case (final from, final known, final songs) when identical(from, liked) && known == names) return songs;
    final songs = [for (final t in liked) if (!t.isPodcast && credits(t.artist, widget.artist.title)) t];
    _likedHere = (liked, names, songs);
    return songs;
  }

  (List<Track>, int, List<Track>)? _likedHere;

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
    _remember(data);
    _saavn.then((profile) => _profile = profile).ignore();
    final carried = _carried(data);
    final combine = context.select<SettingsService?, bool>((s) => s?.combineFollowers ?? true);
    final songs = data.topSongs.where((t) => t.isPlayable).toList();
    final shown = _allSongs ? songs : songs.take(5).toList();
    final byType = <String, List<OnlineResult>>{};
    for (final c in data.collections) {
      byType.putIfAbsent(c.collectionType, () => []).add(c);
    }
    final name = widget.artist.title;
    final sourced = data.image ?? widget.artist.artUrl;
    // Musify leaves its stand-ins out, so what it has is theirs and stays.
    // Elsewhere the looked-up photo, as on your own artist page, goes first:
    // some sources send a stand-in where they have none.
    final own = widget.source is MusifySource && sourced != null;
    final photo = own ? null : context.select((ArtistImageService? images) => images?.cachedPathFor(name));
    if (!own) context.read<ArtistImageService?>()?.pathFor(name);
    final image = photo != null ? null : sourced;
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
            : ClipOval(
                // While Musify's loads, no album cover stands in for a moment.
                child: Artwork(url: image, size: 180, radius: 0, icon: Icons.person_rounded, fallback: own ? null : portrait),
              ),
      ),
      const SizedBox(height: 16),
      Text(widget.artist.title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: FutureBuilder<Map<String, int>>(
          future: _followers,
          builder: (context, snap) => FutureBuilder<Audience?>(
            future: _audience,
            builder: (context, audience) {
              final monthly = audience.data?.monthly ?? carried.monthly;
              final subscribers = audience.data?.subscribers;
              // Every count there is for them, added up: this page's, and what
              // other pages showed earlier.
              final counts = combine
                  ? {...carried.counts, ...?snap.data, 'youtube': ?ArtistMemory.parseCount(subscribers)}
                  : snap.data ?? const <String, int>{};
              // None before this page's own count has answered, then the sum,
              // else the source's own line.
              final waiting = snap.connectionState == ConnectionState.waiting;
              final count = waiting
                  ? null
                  : counts.length == 1 && counts.containsKey('youtube') && subscribers != null
                  ? tr('{0} followers', [subscribers])
                  : counts.isNotEmpty
                  ? followerCountText(counts.values.reduce((a, b) => a + b))
                  : subscribers != null
                  ? tr('{0} followers', [subscribers])
                  : data.subtitle;
              // Not what the page is anyway, which some sources' lines open with.
              final said = count?.split(' • ').where((part) => part != 'Artist' && part != tr('Artist')).join(' • ') ?? '';
              final asking = audience.connectionState == ConnectionState.waiting;
              final listeners = monthly == null ? '' : tr('{0} monthly listeners', [monthly]);
              final style = TextStyle(color: scheme.onSurfaceVariant);
              // One above the other on a phone. A number still on its way keeps
              // its place, so nothing below moves when it comes.
              final rows = !desktopMenus
                  ? [
                      if (listeners.isNotEmpty || asking) listeners,
                      if (said.isNotEmpty || waiting) said,
                    ]
                  : [
                      if (listeners.isNotEmpty || said.isNotEmpty || asking || waiting)
                        [listeners, said].where((part) => part.isNotEmpty).join(' • '),
                    ];
              return Column(children: [for (final row in rows) Text(row, textAlign: TextAlign.center, style: style)]);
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
                playing: artistQueue(widget.source, widget.artist),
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
