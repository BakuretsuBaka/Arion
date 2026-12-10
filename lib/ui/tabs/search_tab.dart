import '../widgets/reload.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/track.dart';
import '../../core/request_cancellation.dart';
import '../../sources/musify.dart';
import '../../core/task_slots.dart';
import '../../services/library.dart';
import '../../services/links.dart';
import '../../services/sharing.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../sources/source.dart';
import '../../sources/saavn.dart';
import '../artist_page.dart';
import '../widgets/artwork.dart';
import '../podcast_pages.dart';
import '../widgets/open_once.dart';
import '../widgets/result_cards.dart';
import '../widgets/source_errors.dart';
import '../widgets/track_actions.dart';
import '../widgets/track_tile.dart';
import '../../l10n/tr.dart';
import '../../services/link_shortener.dart';
import '../../services/playlist_import.dart';
import '../playlist_import_page.dart';
import '../../core/errors.dart';
import '../search_request.dart';
import '../../services/search_ranking.dart';
export '../../services/search_ranking.dart';

enum SearchFilter {
  all,
  songs,
  albums,
  playlists,
  saavn,
  youtube,
  soundcloud,
  musify,
  archive,
  khinsider,
  bandcamp,
  audius,
  mailru,
  web,
  podcasts,
}

typedef _CachedSearch = ({
  DateTime at,
  List<Track> songs,
  List<_AlbumHit> albums,
  List<_AlbumHit> artists,
  List<_AlbumHit> playlists,
  List<(OnlineResult, OnlineSource)> web,
});

class _AlbumHit {
  _AlbumHit(this.result, this.source);
  final OnlineResult result;
  final OnlineSource source;
}

/// One search box over every source — Spotify style.
class SearchTab extends StatefulWidget {
  const SearchTab({super.key, this.initialQuery});

  /// Searched for as soon as the page opens.
  final String? initialQuery;

  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab>
    with AutomaticKeepAliveClientMixin {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  SearchFilter _filter = SearchFilter.all;
  String _query = '';
  int _generation = 0;

  bool _loading = false;
  bool? _wasOffline;
  List<Track> _songs = [];
  List<_AlbumHit> _albums = [];
  List<_AlbumHit> _artists = [];
  List<_AlbumHit> _playlists = [];
  List<(OnlineResult, OnlineSource)> _web = [];
  final Map<String, String> _errors = {};

  /// Requests still running per source id, so an empty source reads
  /// "Searching…" until it has actually answered.
  final Map<String, int> _outstanding = {};

  List<OnlineSource> get _sources {
    final settings = context.read<SettingsService>();
    if (settings.offlineMode) return const [];
    return settings.inSourceOrder(
      context.read<List<OnlineSource>>().where((s) => settings.sourceEnabled(s.id)),
      (s) => s.id,
    );
  }

  /// Whether All also shows podcasts (Settings → Podcasts, and ticked under
  /// Main search).
  bool get _podcastsInAll {
    final settings = context.read<SettingsService>();
    return settings.podcasts && settings.inAllSearch('podcasts');
  }

  /// The sources the normal search asks (Settings → Sources → Main search).
  List<OnlineSource> get _defaultSources {
    final settings = context.read<SettingsService>();
    return _sources.where((s) => settings.inAllSearch(s.id)).toList();
  }

  /// Results from sources outside the normal search, fetched when their
  /// chip is tapped. Kept apart so they don't show up under All.
  final Map<String, _CachedSearch> _extra = {};

  static String? _sourceOf(SearchFilter f) => switch (f) {
    SearchFilter.all ||
    SearchFilter.songs ||
    SearchFilter.albums ||
    SearchFilter.playlists ||
    SearchFilter.podcasts => null,
    SearchFilter.web => 'lucida',
    _ => f.name,
  };

  void _select(SearchFilter f) {
    setState(() => _filter = f);
    final id = _sourceOf(f);
    if (id == null ||
        _query.isEmpty ||
        _defaultSources.any((s) => s.id == id) ||
        _extra.containsKey(id)) {
      return;
    }
    final src = _sources.where((s) => s.id == id).firstOrNull;
    if (src != null) _searchExtra(src, _query, _generation);
  }

  // Independent source limits keep a slow provider from blocking a faster one.
  final _slots = <String, TaskSlots>{};
  final _sourceCache =
      <(Object, String, String), (DateTime, List<OnlineResult>)>{};
  static final _featuredArtist = RegExp(
    r'\s(feat\.?|ft\.)\s',
    caseSensitive: false,
  );

  static Object _sourceKey(OnlineSource source) =>
      source is SaavnSource ? (source, source.host, source.quality) : source;

  RequestCancellation _searchCancellation = RequestCancellation();
  bool _resumeSearch = false;

  Future<List<OnlineResult>> _request(
    OnlineSource source,
    String query,
    String kind,
    int generation,
  ) {
    final key = (_sourceKey(source), query, kind);
    final cached = _sourceCache[key];
    if (cached != null && DateTime.now().difference(cached.$1) < _cacheTtl) {
      return Future.value(cached.$2);
    }
    final cancellation = _searchCancellation;
    return _slots.putIfAbsent(source.id, () => TaskSlots(4)).run(() async {
      if (!mounted ||
          cancellation.isCancelled ||
          generation != _generation ||
          context.read<SettingsService>().offlineMode) {
        return const [];
      }
      final transport = RequestCancellation();
      unawaited(cancellation.signal.then((_) => transport.cancel()));
      final request = transport.run(
        () => switch (kind) {
          'albums' => source.searchAlbums(query),
          'artists' => source.searchArtists(query),
          'playlists' => source.searchPlaylists(query),
          _ =>
            source is MusifySource
                ? source.search(query, withArtwork: false)
                : source.search(query),
        },
      );
      final results = await Future.any([
        request
            .timeout(const Duration(seconds: 25))
            .whenComplete(transport.cancel),
        cancellation.signal.then((_) => const <OnlineResult>[]),
      ]);
      if (cancellation.isCancelled) return const [];
      _sourceCache[key] = (DateTime.now(), results);
      if (_sourceCache.length > 120) {
        _sourceCache.remove(_sourceCache.keys.first);
      }
      return results;
    });
  }

  /// Searches one source that the normal search skips.
  Future<void> _searchExtra(
    OnlineSource source,
    String query,
    int generation,
  ) async {
    _extra[source.id] = (
      at: DateTime.now(),
      songs: [],
      albums: [],
      artists: [],
      playlists: [],
      web: [],
    );
    _errors.remove(source.name);
    final kinds = source.streamable
        ? ['songs', 'albums', 'artists', 'playlists']
        : ['web'];
    setState(() => _outstanding[source.id] = kinds.length);
    await Future.wait(
      kinds.map((kind) async {
        List<OnlineResult> results = const [];
        try {
          results = await _request(source, query, kind, generation);
        } catch (error) {
          if (mounted && generation == _generation) {
            _errors[source.name] = friendlyError(error);
          }
        }
        if (!mounted || generation != _generation) return;
        final previous = _extra[source.id]!;
        List<_AlbumHit> hits() => [
          for (final result in results) _AlbumHit(result, source),
        ];
        setState(() {
          _extra[source.id] = (
            at: previous.at,
            songs: kind == 'songs'
                ? [
                    for (final item in results)
                      if (item.kind == ResultKind.track && item.track != null)
                        item.track!,
                  ]
                : previous.songs,
            albums: kind == 'albums' ? hits() : previous.albums,
            artists: kind == 'artists' ? hits() : previous.artists,
            playlists: kind == 'playlists' ? hits() : previous.playlists,
            web: kind == 'web'
                ? [for (final item in results) (item, source)]
                : previous.web,
          );
          _outstanding.update(source.id, (count) => count - 1);
        });
      }),
    );
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    // Optional so the page also works on its own (tests, previews).
    final requests = context.read<SearchRequests?>();
    _requestSubscriptions = [
      ?requests?.focus.listen((_) => _focusSearch()),
      ?requests?.forSearchTab.listen(_searchFor),
    ];
    final q = widget.initialQuery;
    if (q != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchFor(q));
    }
  }

  /// ⌘R: the same search again, asking the sources rather than the cache.
  void _reload() {
    if (_query.isEmpty) return;
    _cache.removeWhere((key, _) => key.$1 == _query);
    _sourceCache.removeWhere((key, _) => key.$2 == _query);
    _run(_query, force: true);
  }

  List<StreamSubscription<void>> _requestSubscriptions = const [];

  /// Fills in the search box and searches everything, like typing it.
  void _searchFor(String q) {
    if (!mounted) return;
    _controller.text = q;
    setState(() => _filter = SearchFilter.all);
    _run(q, remember: true);
  }

  void _focusSearch() {
    _focus.requestFocus();
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) {
      if (_loading ||
          _outstanding.values.any((count) => count > 0) ||
          _debounce?.isActive == true) {
        _resumeSearch = true;
        _debounce?.cancel();
        _searchCancellation.cancel();
        _generation++;
        _loading = false;
        _outstanding.clear();
      }
    } else if (_resumeSearch) {
      _resumeSearch = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_resumeSearch) _run(_controller.text, force: true);
      });
    }
  }

  @override
  void dispose() {
    _searchCancellation.cancel();
    for (final s in _requestSubscriptions) {
      s.cancel();
    }
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () => _run(v));
  }

  Future<void> _run(
    String raw, {
    bool remember = false,
    bool force = false,
  }) async {
    final q = raw.trim();
    if (!force && q == _query && (!remember || _loading)) {
      if (remember &&
          q.isNotEmpty &&
          !context.read<SettingsService>().offlineMode) {
        context.read<SettingsService>().addRecentSearch(q);
      }
      return;
    }
    _query = q;
    _searchCancellation.cancel();
    _searchCancellation = RequestCancellation();
    final gen = ++_generation;
    _extra.clear();
    _outstanding.clear();
    if (q.isEmpty || context.read<SettingsService>().offlineMode) {
      setState(() {
        _loading = false;
        _songs = [];
        _albums = [];
        _artists = [];
        _playlists = [];
        _web = [];
        _errors.clear();
      });
      return;
    }
    if (remember) context.read<SettingsService>().addRecentSearch(q);
    setState(() {
      _loading = true;
      _songs = [];
      _albums = [];
      _artists = [];
      _playlists = [];
      _web = [];
      _errors.clear();
    });

    final sources = _defaultSources;
    final saavn = sources.whereType<SaavnSource>().firstOrNull;
    final key = (
      q,
      sources.map((source) => source.id).join(','),
      saavn?.host,
      saavn?.quality,
    );
    // Searching from a chip of a source the normal search skips: ask it too.
    final chipSource = _sourceOf(_filter);
    if (chipSource != null && !sources.any((s) => s.id == chipSource)) {
      final src = _sources.where((s) => s.id == chipSource).firstOrNull;
      if (src != null) _searchExtra(src, q, gen);
    }

    final cached = _cache[key];
    if (cached != null && DateTime.now().difference(cached.at) < _cacheTtl) {
      _outstanding.removeWhere((id, _) => !_extra.containsKey(id));
      setState(() {
        _songs = cached.songs;
        _albums = cached.albums;
        _artists = cached.artists;
        _playlists = cached.playlists;
        _web = cached.web;
        _loading = false;
      });
      return;
    }

    final streamable = sources.where((s) => s.streamable).toList();
    final web = sources.where((s) => !s.streamable).toList();
    _outstanding
      ..removeWhere((id, _) => !_extra.containsKey(id))
      ..addAll({
        for (final s in streamable) s.id: 4,
        for (final s in web) s.id: 1,
      });
    // One slot per source and kind; null until that source answers.
    final songSlots = List<List<Track>?>.filled(streamable.length, null);
    final albumSlots = List<List<_AlbumHit>?>.filled(streamable.length, null);
    final artistSlots = List<List<_AlbumHit>?>.filled(streamable.length, null);
    final playlistSlots = List<List<_AlbumHit>?>.filled(
      streamable.length,
      null,
    );
    final webSlots = List<List<(OnlineResult, OnlineSource)>?>.filled(
      web.length,
      null,
    );

    // Show results as each source answers instead of waiting for the slowest
    // one (SoundCloud through yt-dlp and archive.org take a few seconds;
    // Saavn and YouTube Music answer in well under one).
    Timer? pendingPublish;
    void publish({bool done = false}) {
      if (!mounted || gen != _generation) return;
      List<T> got<T>(List<List<T>?> slots) => [for (final l in slots) ...?l];
      List<List<T>> each<T>(List<List<T>?> slots) => [
        for (final l in slots) l ?? <T>[],
      ];
      final songs = rank(
        q,
        interleave(each(songSlots)),
        (t) => (t.title, t.artist),
      );
      final albums = rank(
        q,
        interleave(each(albumSlots)),
        (a) => (a.result.title, a.result.subtitle),
      );
      final artists = rank(
        q,
        // "X feat. Y" credits show up as separate artists on Saavn; they're noise here.
        interleave(
          each(artistSlots),
        ).where((a) => !_featuredArtist.hasMatch(a.result.title)).toList(),
        (a) => (a.result.title, ''),
      );
      final playlists = interleave(each(playlistSlots));
      final webHits = got(webSlots);
      setState(() {
        _songs = songs;
        _albums = albums;
        _artists = artists;
        _playlists = playlists;
        _web = webHits;
        _loading = !done;
      });
      if (done && _errors.isEmpty) {
        _cache[key] = (
          at: DateTime.now(),
          songs: songs,
          albums: albums,
          artists: artists,
          playlists: playlists,
          web: webHits,
        );
        if (_cache.length > 30) _cache.remove(_cache.keys.first);
      }
    }

    // Several sources often answer within the same few milliseconds; redraw once per frame.
    void schedule() {
      pendingPublish ??= Timer(const Duration(milliseconds: 60), () {
        pendingPublish = null;
        publish();
      });
    }

    Future<void> fill<T>(
      OnlineSource s,
      Future<List<T>> f,
      List<List<T>?> slots,
      int i,
    ) async {
      try {
        slots[i] = await f;
      } catch (e) {
        if (mounted && gen == _generation) {
          _errors[s.name] = friendlyError(e);
        }
        slots[i] = <T>[];
      }
      if (!mounted || gen != _generation) return;
      _outstanding.update(s.id, (n) => n - 1, ifAbsent: () => 0);
      schedule();
    }

    List<_AlbumHit> hits(OnlineSource s, List<OnlineResult> r) => [
      for (final x in r) _AlbumHit(x, s),
    ];
    await Future.wait([
      for (var i = 0; i < streamable.length; i++) ...[
        fill(
          streamable[i],
          _request(streamable[i], q, 'songs', gen).then(
            (r) => [
              for (final x in r)
                if (x.kind == ResultKind.track && x.track != null) x.track!,
            ],
          ),
          songSlots,
          i,
        ),
        fill(
          streamable[i],
          _request(
            streamable[i],
            q,
            'albums',
            gen,
          ).then((r) => hits(streamable[i], r)),
          albumSlots,
          i,
        ),
        fill(
          streamable[i],
          _request(
            streamable[i],
            q,
            'artists',
            gen,
          ).then((r) => hits(streamable[i], r)),
          artistSlots,
          i,
        ),
        fill(
          streamable[i],
          _request(
            streamable[i],
            q,
            'playlists',
            gen,
          ).then((r) => hits(streamable[i], r)),
          playlistSlots,
          i,
        ),
      ],
      for (var i = 0; i < web.length; i++)
        fill(
          web[i],
          _request(
            web[i],
            q,
            'web',
            gen,
          ).then((r) => [for (final x in r) (x, web[i])]),
          webSlots,
          i,
        ),
    ]);
    pendingPublish?.cancel();
    publish(done: true);
  }

  /// Recent searches' results, so going back to one (or retyping it) is instant.
  static final _cache = <(String, String, String?, int?), _CachedSearch>{};
  static const _cacheTtl = Duration(minutes: 10);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Reloadable(onReload: _reload, child: _searchPage(context));
  }

  Widget _searchPage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final offline = context.select<SettingsService, bool>((s) => s.offlineMode);
    context.select<SettingsService, String>((s) => s.sourceOrderKey);
    final filter = _filterEnabled(_filter) ? _filter : SearchFilter.all;
    if (_wasOffline != null && _wasOffline != offline && _query.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _loading = false;
        _run(_controller.text, remember: true);
      });
    }
    _wasOffline = offline;
    final local = offline ? _libraryMatches(context) : const <Track>[];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
          child: SearchBar(
            controller: _controller,
            focusNode: _focus,
            hintText: tr(
              offline
                  ? 'Search your library'
                  : 'What do you want to listen to?',
            ),
            leading: const Padding(
              padding: EdgeInsets.only(left: 8),
              child: Icon(Icons.search_rounded),
            ),
            trailing: [
              if (_controller.text.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () {
                    _controller.clear();
                    _run('');
                    _focus.requestFocus();
                  },
                ),
            ],
            onChanged: _onChanged,
            onSubmitted: (v) async {
              if (offline) {
                await _run(v, remember: true);
                return;
              }
              // A pasted music or playlist link opens directly, like Spotify.
              if (PlaylistCode.decode(v) != null) {
                await openPlaylistCode(context, v);
                return;
              }
              if (LinkShortener.find(v) != null) {
                if (await openPlaylistCode(context, v) || !context.mounted) return;
              }
              if (MusicLink.parse(v) != null) {
                await openMusicLink(context, v);
                return;
              }
              // A Spotify / Deezer / Apple Music playlist link: offer to import it.
              if (PlaylistImport.isImportLink(v)) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PlaylistImportPage(link: v.trim()),
                  ),
                );
                return;
              }
              _run(v, remember: true);
            },
            elevation: const WidgetStatePropertyAll(0),
            backgroundColor: WidgetStatePropertyAll(
              scheme.surfaceContainerHigh,
            ),
          ),
        ),
        if (!offline && _query.isNotEmpty)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final (f, label) in [
                  (SearchFilter.all, 'All'),
                  (SearchFilter.songs, 'Songs'),
                  (SearchFilter.albums, 'Albums'),
                  (SearchFilter.playlists, 'Playlists'),
                  // The sources, in the order you arranged them in Settings.
                  ...context.read<SettingsService>().inSourceOrder(const [
                    (SearchFilter.saavn, 'Saavn'),
                    (SearchFilter.youtube, 'YouTube Music'),
                    (SearchFilter.soundcloud, 'SoundCloud'),
                    (SearchFilter.musify, 'Musify'),
                    (SearchFilter.archive, 'Archive'),
                    (SearchFilter.khinsider, 'KHInsider'),
                    (SearchFilter.bandcamp, 'Bandcamp'),
                    (SearchFilter.audius, 'Audius'),
                    (SearchFilter.mailru, 'Mail.ru'),
                    (SearchFilter.web, 'Lucida'),
                  ], (chip) => _sourceOf(chip.$1)!),
                  (SearchFilter.podcasts, 'Podcasts'),
                ])
                  if (_filterEnabled(f))
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(label),
                        selected: filter == f,
                        onSelected: (_) => _select(f),
                      ),
                    ),
              ],
            ),
          ),
        if (!offline && _loading) const LinearProgressIndicator(minHeight: 2),
        // Keyed by filter so each view starts at the top.
        Expanded(
          child: offline
              ? (local.isEmpty
                    ? Center(
                        child: Text(
                          tr(
                            _query.isEmpty
                                ? 'Search your library'
                                : 'No songs found',
                          ),
                        ),
                      )
                    : _songList(local))
              : KeyedSubtree(
                  key: ValueKey(filter),
                  child: _query.isEmpty
                      ? _browse(context)
                      : _results(context, filter),
                ),
        ),
      ],
    );
  }

  /// Source chips only for sources that are switched on.
  bool _filterEnabled(SearchFilter f) {
    if (f == SearchFilter.podcasts) {
      return context.select<SettingsService, bool>((s) => s.podcasts);
    }
    final id = _sourceOf(f);
    return id == null ||
        context.select<SettingsService, bool>((s) => s.sourceEnabled(id));
  }

  // ---------- empty state ----------
  Widget _browse(BuildContext context) {
    final settings = context.watch<SettingsService>();
    final recent = settings.recentSearches;
    final scheme = Theme.of(context).colorScheme;
    if (recent.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_rounded,
                size: 64,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                tr('Search songs, albums and artists'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                tr(
                  'Saavn, YouTube Music, SoundCloud, Musify, Internet Archive and KHInsider, plus your library',
                ),
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 12, 4),
          child: Row(
            children: [
              Text(
                tr('Recent searches'),
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              TextButton(
                onPressed: settings.clearRecentSearches,
                child: Text(tr('Clear')),
              ),
            ],
          ),
        ),
        for (final r in recent)
          ListTile(
            leading: const Icon(Icons.history_rounded),
            title: Text(r),
            onTap: () {
              _controller.text = r;
              _run(r, remember: true);
            },
          ),
      ],
    );
  }

  // ---------- results ----------
  /// Shown instead of an empty-results message while sources are still answering.
  Widget _searching([String text = 'Searching…']) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(strokeWidth: 3),
        ),
        const SizedBox(height: 12),
        Text(
          text,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );

  Widget _results(BuildContext context, SearchFilter filter) {
    final nothing =
        _songs.isEmpty &&
        _albums.isEmpty &&
        _artists.isEmpty &&
        _playlists.isEmpty &&
        _web.isEmpty;
    final combined = _sourceOf(filter) == null && filter != SearchFilter.podcasts;
    if (combined && _loading && nothing) return _searching();
    if (combined &&
        !_loading &&
        _songs.isEmpty &&
        _albums.isEmpty &&
        _artists.isEmpty &&
        _playlists.isEmpty &&
        _web.isEmpty) {
      final none = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _errors.isEmpty
                ? tr('No results for “{0}”', [_query])
                : tr('Search failed: {0}', [
                    _errors.entries
                        .map((e) => '${e.key}: ${e.value}')
                        .join('\n'),
                  ]),
            textAlign: TextAlign.center,
          ),
        ),
      );
      // A show's name may match no song at all.
      if (filter == SearchFilter.all && _podcastsInAll) {
        return ListView(children: [PodcastSearchRow(query: _query, heading: _heading('Podcasts'), orElse: SizedBox(height: 240, child: none))]);
      }
      return none;
    }
    return switch (filter) {
      SearchFilter.all => _all(context),
      SearchFilter.songs =>
        _songs.isNotEmpty
            ? _songList(_songs)
            : _loading
            ? _searching()
            : Center(child: Text(tr('No songs found'))),
      SearchFilter.albums =>
        _albums.isNotEmpty
            ? _albumGrid(context)
            : _loading
            ? _searching()
            : Center(child: Text(tr('No albums found'))),
      SearchFilter.playlists =>
        _playlists.isNotEmpty
            ? _playlistGrid(context)
            : _loading
            ? _searching()
            : Center(child: Text(tr('No playlists found'))),
      SearchFilter.web => _webList(context),
      SearchFilter.podcasts => PodcastSearchResults(query: _query),
      SearchFilter.saavn ||
      SearchFilter.youtube ||
      SearchFilter.soundcloud ||
      SearchFilter.musify ||
      SearchFilter.archive ||
      SearchFilter.khinsider ||
      SearchFilter.bandcamp ||
      SearchFilter.audius ||
      SearchFilter.mailru => _sourceView(context, filter.name),
    };
  }

  void _playSong(Track t, List<Track> list) {
    final player = context.read<PlayerService>();
    final settings = context.read<SettingsService>();
    final from = tr('Search: {0}', [_query]);
    if (settings.queueSearchResults) {
      player.playQueue(list, start: list.indexOf(t), from: from);
      return;
    }
    // Like Spotify: only this song, not the other results.
    player.playQueue([t], from: from);
  }

  Widget _songList(List<Track> songs) => ListView.builder(
    padding: const EdgeInsets.only(bottom: 16),
    itemCount: songs.length,
    itemBuilder: (context, i) =>
        TrackTile(track: songs[i], onTap: () => _playSong(songs[i], songs)),
  );

  Widget _heading(String s, {VoidCallback? onMore}) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
    child: Row(
      children: [
        Text(
          s,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        const Spacer(),
        if (onMore != null)
          TextButton(onPressed: onMore, child: Text(tr('See all'))),
      ],
    ),
  );

  List<Track> _libraryMatches(BuildContext context) {
    context.select((LibraryService library) => library.contentRevision);
    return context.read<LibraryService>().search(_query);
  }

  Widget _all(BuildContext context) {
    final inLibrary = _libraryMatches(context).take(4).toList();
    // An artist whose name is exactly the query beats any song (like Spotify).
    final topArtist = _artists
        .where((a) => relevance(_query, a.result.title, '') == 100)
        .firstOrNull;
    final top = topArtist == null ? _songs.firstOrNull : null;
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _errorBanner(context),
        if (topArtist != null) ...[
          _heading('Top result'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Card(
              elevation: 0,
              color: scheme.surfaceContainerHigh,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => openOnce(
                  Navigator.of(context),
                  artistPageKey(topArtist.result.title),
                  (_) => ArtistPage(
                    artist: topArtist.result,
                    source: topArtist.source,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      ClipOval(
                        child: Artwork(
                          url: topArtist.result.artUrl,
                          size: 64,
                          radius: 0,
                          icon: Icons.person_rounded,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              topArtist.result.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              tr('Artist • {0}', [topArtist.source.name]),
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        if (top != null) ...[
          _heading('Top result'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Card(
              elevation: 0,
              color: scheme.surfaceContainerHigh,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _playSong(top, _songs),
                onLongPress: () => showTrackActions(context, top),
                onSecondaryTapUp: (d) =>
                    showTrackMenuAt(context, top, d.globalPosition),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Artwork(track: top, url: top.artUrl, size: 64, radius: 4),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              top.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              tr('Song • {0} • {1}', [
                                top.artist,
                                top.origin.label,
                              ]),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      LikeButton(track: top),
                      IconButton.filled(
                        iconSize: 24,
                        onPressed: () => _playSong(top, _songs),
                        icon: const Icon(Icons.play_arrow_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        if (_songs.length > (top == null ? 0 : 1)) ...[
          _heading(
            'Songs',
            onMore: () => setState(() => _filter = SearchFilter.songs),
          ),
          for (final t in _songs.skip(top == null ? 0 : 1).take(8))
            TrackTile(track: t, onTap: () => _playSong(t, _songs)),
        ],
        if (_artists.isNotEmpty) ...[
          _heading('Artists'),
          CardRow(
            height: 200,
            width: 140,
            children: [
              for (final a in _artists.take(12))
                ArtistCard(result: a.result, source: a.source),
            ],
          ),
        ],
        if (_albums.isNotEmpty) ...[
          _heading(
            'Albums',
            onMore: () => setState(() => _filter = SearchFilter.albums),
          ),
          CardRow(
            children: [
              for (final a in _albums.take(24))
                CollectionCard(result: a.result, source: a.source),
            ],
          ),
        ],
        if (_playlists.isNotEmpty) ...[
          _heading('Playlists'),
          CardRow(
            children: [
              for (final a in _playlists.take(24))
                CollectionCard(result: a.result, source: a.source),
            ],
          ),
        ],
        if (_podcastsInAll)
          PodcastSearchRow(
            query: _query,
            heading: _heading('Podcasts', onMore: () => setState(() => _filter = SearchFilter.podcasts)),
          ),
        if (inLibrary.isNotEmpty) ...[
          _heading('In your library'),
          for (final t in inLibrary)
            TrackTile(track: t, onTap: () => _playSong(t, inLibrary)),
        ],
        if (_web.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.public_rounded),
            title: Text(tr('Search on Lucida (Qobuz, Tidal, Deezer…)')),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => setState(() => _filter = SearchFilter.web),
          ),
      ],
    );
  }

  Widget _sourceView(BuildContext context, String sourceId) {
    final extra = _extra[sourceId];
    final songs = [
      ..._songs,
      ...?extra?.songs,
    ].where((t) => t.origin.name == sourceId).toList();
    bool mine(_AlbumHit a) => a.source.id == sourceId;
    final albums = [..._albums, ...?extra?.albums].where(mine).toList();
    final artists = [..._artists, ...?extra?.artists].where(mine).toList();
    final playlists = [
      ..._playlists,
      ...?extra?.playlists,
    ].where(mine).toList();
    final source = _sources.where((s) => s.id == sourceId).firstOrNull;
    if (source == null) return _all(context);
    final error = _errors[source.name];
    if (songs.isEmpty &&
        albums.isEmpty &&
        artists.isEmpty &&
        playlists.isEmpty) {
      if ((_outstanding[sourceId] ?? 0) > 0) {
        return _searching('Searching ${source.name}…');
      }
      return Center(
        child: Text(
          error == null
              ? tr('No results on this source')
              : tr('Search failed: {0}', [error]),
          textAlign: TextAlign.center,
        ),
      );
    }
    return CustomScrollView(
      slivers: [
        SliverList.list(
          children: [
            if (artists.isNotEmpty) ...[
              _heading('Artists'),
              CardRow(
                height: 200,
                width: 140,
                children: [
                  for (final a in artists)
                    ArtistCard(result: a.result, source: a.source),
                ],
              ),
            ],
            if (albums.isNotEmpty) ...[
              _heading(
                sourceId == 'archive' ? tr('Collections') : tr('Albums'),
              ),
              CardRow(
                children: [
                  for (final a in albums)
                    CollectionCard(
                      result: a.result,
                      source: a.source,
                      showSource: false,
                    ),
                ],
              ),
            ],
            if (playlists.isNotEmpty) ...[
              _heading('Playlists'),
              CardRow(
                children: [
                  for (final a in playlists)
                    CollectionCard(
                      result: a.result,
                      source: a.source,
                      showSource: false,
                    ),
                ],
              ),
            ],
            if (songs.isNotEmpty) _heading('Songs'),
          ],
        ),
        SliverList.builder(
          itemCount: songs.length,
          itemBuilder: (_, i) => TrackTile(
            track: songs[i],
            onTap: () => _playSong(songs[i], songs),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _errorBanner(BuildContext context) {
    if (_errors.isEmpty || _loading) return const SizedBox.shrink();
    return SourceErrors(errors: Map.of(_errors));
  }

  Widget _albumGrid(BuildContext context) => GridView.builder(
    padding: const EdgeInsets.all(16),
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 200,
      mainAxisSpacing: 16,
      crossAxisSpacing: 16,
      childAspectRatio: 0.72,
    ),
    itemCount: _albums.length,
    itemBuilder: (context, i) =>
        CollectionCard(result: _albums[i].result, source: _albums[i].source),
  );

  Widget _playlistGrid(BuildContext context) => GridView.builder(
    padding: const EdgeInsets.all(16),
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 200,
      mainAxisSpacing: 16,
      crossAxisSpacing: 16,
      childAspectRatio: 0.72,
    ),
    itemCount: _playlists.length,
    itemBuilder: (context, i) => CollectionCard(
      result: _playlists[i].result,
      source: _playlists[i].source,
    ),
  );

  Widget _webList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
          child: Text(
            tr('These open on the source website.'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ),
        if (_web.isEmpty && (_extra['lucida']?.web.isEmpty ?? true))
          Padding(
            padding: const EdgeInsets.all(32),
            child: Center(
              child: (_outstanding['lucida'] ?? 0) > 0
                  ? _searching('Searching Lucida…')
                  : Text(tr('No results on this source')),
            ),
          ),
        for (final (r, s) in [..._web, ...?_extra['lucida']?.web])
          ListTile(
            leading: r.artUrl == null
                ? CircleAvatar(radius: 24, child: Icon(s.icon))
                : Artwork(url: r.artUrl, size: 48, radius: 10),
            title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              [s.name, r.subtitle].where((x) => x.isNotEmpty).join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.open_in_new_rounded),
            onTap: r.pageUrl == null
                ? null
                : () => launchUrl(
                    Uri.parse(r.pageUrl!),
                    mode: LaunchMode.externalApplication,
                  ),
          ),
      ],
    );
  }
}
