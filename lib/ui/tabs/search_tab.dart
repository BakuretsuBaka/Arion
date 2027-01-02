import '../../services/lyrics.dart';
import '../../services/arion_server.dart';
import '../widgets/hide_keyboard.dart';
import '../../sources/youtube_music.dart';
import '../widgets/browse_categories.dart';
import '../widgets/findable.dart';
import '../../services/playlist_upload.dart';
import '../widgets/reload.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../core/request_cancellation.dart';
import '../../sources/direct_link.dart';
import '../../sources/site_link.dart';
import '../../sources/musify.dart';
import '../../core/task_slots.dart';
import '../../services/library.dart';
import '../../services/genre_lookup.dart';
import '../../services/links.dart';
import '../../services/sharing.dart';
import '../../services/player.dart';
import '../../services/recent_item.dart';
import '../../services/user_library.dart';
import '../../services/settings.dart';
import '../../sources/podcasts.dart';
import '../../sources/source.dart';
import '../../sources/saavn.dart';
import '../artist_page.dart';
import '../widgets/artwork.dart';
import '../widgets/chip_pages.dart';
import '../widgets/khinsider_songs_tile.dart';
import '../../services/game_songs.dart';
import '../podcast_pages.dart';
import '../../services/podcast_links.dart';
import '../widgets/open_once.dart';
import '../widgets/recent_item_tile.dart';
import '../widgets/result_cards.dart';
import '../widgets/source_errors.dart';
import '../widgets/track_actions.dart';
import '../widgets/song_selection.dart';
import '../widgets/track_tile.dart';
import '../../l10n/tr.dart';
import '../../services/playlist_import.dart';
import '../../services/songlink.dart';
import '../playlist_import_page.dart';
import '../../core/errors.dart';
import '../search_request.dart';
import '../../services/search_ranking.dart';
import '../../services/song_match.dart';
import '../../core/track_query.dart';
import '../../services/year_lookup.dart';
import '../jam_qr.dart';
import '../../services/song_code.dart';
import '../../services/jam.dart' show jamCodeIn;
import '../widgets/tab_shell.dart';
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
  zophar,
  bandcamp,
  audius,
  mailru,
  listenfree,
  hifi,
  netease,
  catalog,
  independent,
  games,
  podcasts,
}

/// The chips that stand for several sources (Settings → Search chips). The
/// Internet Archive keeps its own chip.
const searchGroups = {
  SearchFilter.catalog: {'saavn', 'youtube', 'listenfree', 'hifi', 'musify', 'mailru', 'netease'},
  SearchFilter.independent: {'soundcloud', 'bandcamp', 'audius'},
  SearchFilter.games: {'khinsider', 'zophar'},
};

typedef _CachedSearch = ({
  DateTime at,
  List<Track> songs,
  List<_AlbumHit> albums,
  List<_AlbumHit> artists,
  List<_AlbumHit> playlists,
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

  /// On a phone, from clicking the bar until Cancel: the recent searches stay,
  /// like Spotify's, also when something in them closed the keyboard.
  bool _browsingRecent = false;

  void _onFocus() {
    final phone = defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;
    if (phone && _focus.hasFocus && !_browsingRecent) setState(() => _browsingRecent = true);
  }

  /// On a computer, a click elsewhere leaves the bar once the mouse button is
  /// let go. Leaving it on the way down swapped the recent searches for the
  /// moods for a moment when that click opens another tab.
  static bool get _mouse => switch (defaultTargetPlatform) {
    TargetPlatform.linux || TargetPlatform.macOS || TargetPlatform.windows => true,
    _ => false,
  };
  bool _clickedAway = false;

  void _cancelSearch() {
    _controller.clear();
    _run('');
    _focus.unfocus();
    setState(() => _browsingRecent = false);
  }
  Timer? _debounce;
  SearchFilter _filter = SearchFilter.all;
  String _query = '';
  int _generation = 0;

  bool _loading = false;
  bool? _wasOffline;
  String? _scope;
  List<Track> _songs = [];
  List<_AlbumHit> _albums = [];
  List<_AlbumHit> _artists = [];
  List<_AlbumHit> _playlists = [];
  final Map<String, String> _errors = {};

  /// Requests still running per source id, so an empty source reads
  /// "Searching…" until it has actually answered.
  final Map<String, int> _outstanding = {};

  /// The sources the shown search went to: a source's or a group's chip asks
  /// only those, the other views all of those the normal search includes.
  Set<String> _asked = {};

  /// What it asked them for: the Songs, Albums and Playlists chips only theirs.
  Set<String> _askedKinds = {};

  static Set<String> _kindsFor(SearchFilter f) => switch (f) {
    SearchFilter.songs => const {'songs'},
    SearchFilter.albums => const {'albums'},
    SearchFilter.playlists => const {'playlists'},
    _ => const {'songs', 'albums', 'artists', 'playlists'},
  };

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

  /// The sources the normal search asks (Settings → Search & sources → Main search).
  List<OnlineSource> get _defaultSources {
    final settings = context.read<SettingsService>();
    return _sources.where((s) => settings.inAllSearch(s.id)).toList();
  }

  /// Results from sources outside the normal search, fetched when their
  /// chip is tapped. Kept apart so they don't show up under All.
  final Map<String, _CachedSearch> _extra = {};

  /// The sources a chip stands for; null for those that show all of them.
  static Set<String>? _sourcesOf(SearchFilter f) => switch (f) {
    SearchFilter.all ||
    SearchFilter.songs ||
    SearchFilter.albums ||
    SearchFilter.playlists ||
    SearchFilter.podcasts => null,
    _ => searchGroups[f] ?? {f.name},
  };

  void _select(SearchFilter f) {
    setState(() => _filter = f);
    if (_query.isEmpty || f == SearchFilter.podcasts) return;
    final ids = _sourcesOf(f);
    if (ids == null) {
      // Less was asked so far than this view shows: the rest is wanted too.
      final wanted = {for (final s in _defaultSources) s.id};
      if (_asked.length != wanted.length || !_asked.containsAll(wanted) || !_askedKinds.containsAll(_kindsFor(f))) {
        _run(_query, force: true);
      }
      return;
    }
    final more = [for (final s in _sources) if (ids.contains(s.id) && !_extra.containsKey(s.id)) s];
    if (more.any((s) => _asked.contains(s.id)) && !_askedKinds.containsAll(_kindsFor(f))) {
      _run(_query, force: true);
      return;
    }
    for (final s in more) {
      if (!_asked.contains(s.id)) _searchExtra(s, _query, _generation);
    }
  }

  // Independent source limits keep a slow provider from blocking a faster one.
  final _slots = <String, TaskSlots>{};
  final _sourceCache =
      <(Object, String, String), (DateTime, List<OnlineResult>)>{};
  static final _featuredArtist = RegExp(
    r'\s(feat\.?|ft\.)\s',
    caseSensitive: false,
  );

  static Object _sourceKey(OnlineSource source) => (source, source.configKey);

  RequestCancellation _searchCancellation = RequestCancellation();
  bool _resumeSearch = false;

  /// [source]'s answers to [query], held to its "artist:", "year:" and other
  /// fields. Only the answers are kept: what a field says about a song (a file
  /// downloaded since, a year learnt since) is asked every time.
  Future<List<OnlineResult>> _request(
    OnlineSource source,
    String query,
    String kind,
    int generation,
  ) async {
    final results = await _answers(source, query, kind, generation);
    final fields = FieldQuery(query);
    if (fields.isEmpty) return results;
    // Lyrics are searched in your own songs.
    if (fields.lyrics.isNotEmpty) return const [];
    final cancellation = _searchCancellation;
    // Years the source didn't say, looked up for the first songs.
    if (fields.years.isNotEmpty && kind == 'songs' && YearLookup.shared != null) {
      final songs = [for (final r in results.take(30)) ?r.track];
      int known() => songs.where((t) => YearLookup.yearFor(t) != null).length;
      Future<void> look() async {
        for (final t in songs) {
          if (cancellation.isCancelled) return;
          await YearLookup.shared!.ensure(t);
        }
      }
      final looking = look();
      var late = false;
      await looking.timeout(const Duration(seconds: 20), onTimeout: () => late = true);
      if (cancellation.isCancelled) return const [];
      if (late) {
        final before = known();
        // Show the ones whose year came in after all.
        unawaited(looking.then((_) {
          if (mounted && generation == _generation && known() > before) _run(_query, force: true);
        }));
      }
    }
    return [
      for (final r in results)
        if (switch (kind) {
          'albums' => !fields.songOnly && fields.album(r.title) && fields.artist(r.subtitle) && fields.console(r.console),
          'artists' => !fields.songOnly && fields.albums.isEmpty && fields.consoles.isEmpty && fields.artist(r.title),
          'playlists' => false,
          _ => r.track == null || fields.track(r.track!, yearOf: YearLookup.yearFor, genresOf: GenreLookup.genresOf),
        })
          r,
    ];
  }

  Future<List<OnlineResult>> _answers(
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
      // "artist:" and "album:" are asked for as plain words, then what comes
      // back is held to them.
      final asked = FieldQuery(query).plain;
      if (asked.isEmpty) return const [];
      final transport = RequestCancellation();
      unawaited(cancellation.signal.then((_) => transport.cancel()));
      final request = transport.run(
        () => switch (kind) {
          'albums' => source.searchAlbums(asked),
          'artists' => source.searchArtists(asked),
          'playlists' => source.searchPlaylists(asked),
          _ =>
            source is MusifySource
                ? source.search(asked, withArtwork: false)
                : source.search(asked),
        },
      );
      final results = await Future.any([
        request
            .timeout(source is SaavnSource ? SaavnSource.requestTimeout : const Duration(seconds: 25))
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

  /// Searches one more source for the query shown.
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
    );
    _errors.remove(source.name);
    const kinds = ['songs', 'albums', 'artists', 'playlists'];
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
    _focus.addListener(_onFocus);
    // Optional so the page also works on its own (tests, previews).
    final requests = context.read<SearchRequests?>();
    _requestSubscriptions = [
      ?requests?.focus.listen((_) => _focusSearch()),
      ?requests?.forSearchTab.listen(_searchFor),
      ?requests?.restarted.where((page) => page == 'search').listen((_) {
        _filter = SearchFilter.all;
        _cancelSearch();
      }),
    ];
    final q = widget.initialQuery;
    if (q != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchFor(q));
    }
  }

  int _reloads = 0;

  /// ⌘R: the same search again, asking the sources rather than the cache.
  void _reload() {
    if (_query.isEmpty) return;
    _cache.removeWhere((key, _) => key.$1 == _query);
    _sourceCache.removeWhere((key, _) => key.$2 == _query);
    for (final source in _sources) {
      source.forget();
    }
    context.read<PodcastSource?>()?.forgetSearches();
    // The podcast results are widgets of their own: new ones ask again.
    _reloads++;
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

  /// A link or playlist code: opened with Enter, never worth searching for.
  @visibleForTesting
  static bool isLinkText(String v) => ArionServer.shortLink(v) != null || SiteLink.parse(v) != null || PlaylistCode.decode(v) != null || SongCode.decode(v) != null;

  void _onChanged(String v) {
    setState(() {});
    _debounce?.cancel();
    if (isLinkText(v)) return;
    _debounce = Timer(const Duration(milliseconds: 450), () => _run(v));
  }

  Future<void> _run(
    String raw, {
    bool remember = false,
    bool force = false,
  }) async {
    // Whatever was typed before this no longer counts; searching the same again
    // by itself ([force]) leaves what is being typed alone.
    if (!force) _debounce?.cancel();
    // A code is opened, never sent to a source: it can hold a private address.
    final q = SongCode.decode(raw) != null ? '' : raw.trim();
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
      _asked = {};
      _askedKinds = {};
      setState(() {
        _loading = false;
        _songs = [];
        _albums = [];
        _artists = [];
        _playlists = [];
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
      _errors.clear();
    });

    final chip = _filterEnabled(_filter, listen: false) ? _sourcesOf(_filter) : null;
    final sources = chip != null
        ? _sources.where((s) => chip.contains(s.id)).toList()
        : _filter == SearchFilter.podcasts
        ? const <OnlineSource>[]
        : _defaultSources;
    _asked = {for (final s in sources) s.id};
    final kinds = _askedKinds = _kindsFor(_filter);
    final key = (
      q,
      '${sources.map((source) => '${source.id}:${source.configKey}').join(',')}|${kinds.join(',')}',
    );

    // What these keep can change with a download or a year learnt: filtered
    // afresh from the sources' kept answers.
    final changing = FieldQuery(q).formats.isNotEmpty || FieldQuery(q).years.isNotEmpty || FieldQuery(q).genres.isNotEmpty;
    final cached = changing ? null : _cache[key];
    if (cached != null && DateTime.now().difference(cached.at) < _cacheTtl) {
      _outstanding.removeWhere((id, _) => !_extra.containsKey(id));
      setState(() {
        _songs = cached.songs;
        _albums = cached.albums;
        _artists = cached.artists;
        _playlists = cached.playlists;
        _loading = false;
      });
      return;
    }

    _outstanding
      ..removeWhere((id, _) => !_extra.containsKey(id))
      ..addAll({for (final s in sources) s.id: kinds.length});
    // One slot per source and kind; null until that source answers.
    final songSlots = List<List<Track>?>.filled(sources.length, null);
    final albumSlots = List<List<_AlbumHit>?>.filled(sources.length, null);
    final artistSlots = List<List<_AlbumHit>?>.filled(sources.length, null);
    final playlistSlots = List<List<_AlbumHit>?>.filled(
      sources.length,
      null,
    );
    // Show results as each source answers instead of waiting for the slowest
    // one (SoundCloud through yt-dlp and archive.org take a few seconds;
    // Saavn and YouTube Music answer in well under one).
    final asked = FieldQuery(q).plain;
    Timer? pendingPublish;
    void publish({bool done = false}) {
      if (!mounted || gen != _generation) return;
      List<List<T>> each<T>(List<List<T>?> slots) => [
        for (final l in slots) l ?? <T>[],
      ];
      final songs = rank(
        asked,
        interleave(each(songSlots)),
        (t) => (t.title, t.artist),
        catalog: (t) => catalogSources.contains(t.origin.name),
      );
      final albums = rank(
        asked,
        interleave(each(albumSlots)),
        (a) => (a.result.title, a.result.subtitle),
        catalog: (a) => catalogSources.contains(a.source.id),
      );
      final artists = rank(
        asked,
        // "X feat. Y" credits show up as separate artists on Saavn; they're noise here.
        interleave(
          each(artistSlots),
        ).where((a) => !_featuredArtist.hasMatch(a.result.title)).toList(),
        (a) => (a.result.title, ''),
        catalog: (a) => catalogSources.contains(a.source.id),
      );
      final playlists = interleave(each(playlistSlots));
      setState(() {
        _songs = songs;
        _albums = albums;
        _artists = artists;
        _playlists = playlists;
        _loading = !done;
      });
      if (done && _errors.isEmpty) {
        _cache[key] = (
          at: DateTime.now(),
          songs: songs,
          albums: albums,
          artists: artists,
          playlists: playlists,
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
    Future<void> collections(int i, String kind, List<List<_AlbumHit>?> slots) =>
        fill(sources[i], _request(sources[i], q, kind, gen).then((r) => hits(sources[i], r)), slots, i);
    await Future.wait([
      for (var i = 0; i < sources.length; i++) ...[
        if (kinds.contains('songs'))
          fill(
            sources[i],
            _request(sources[i], q, 'songs', gen).then(
              (r) => [
                for (final x in r)
                  if (x.kind == ResultKind.track && x.track != null) x.track!,
              ],
            ),
            songSlots,
            i,
          ),
        if (kinds.contains('albums')) collections(i, 'albums', albumSlots),
        if (kinds.contains('artists')) collections(i, 'artists', artistSlots),
        if (kinds.contains('playlists')) collections(i, 'playlists', playlistSlots),
      ],
    ]);
    pendingPublish?.cancel();
    publish(done: true);
  }

  /// Recent searches' results, so going back to one (or retyping it) is instant.
  static final _cache = <(String, String), _CachedSearch>{};
  static const _cacheTtl = Duration(minutes: 10);

  Future<void> _scan() async {
    final code = await wholeScreen(context).push<String>(
      MaterialPageRoute(builder: (_) => const JamQrScanner(songs: true)),
    );
    if (code != null && mounted) await openMusicLink(context, code);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Reloadable(onReload: _reload, child: Findable(onFind: _focusSearch, child: HideKeyboardOnScroll(child: _searchPage(context))));
  }

  Widget _searchPage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final offline = context.select<SettingsService, bool>((s) => s.offlineMode);
    // Which sources are on and in the normal search: what is shown was found
    // with these.
    final sources = _sources;
    // A list of songs that has come, changed or gone makes for other results.
    final list = context.select<KhinsiderSongs?, DateTime?>((s) => s?.from);
    final chosen = context.select<SettingsService, String>(
      (s) => [for (final x in sources) if (s.sourceEnabled(x.id)) '${x.id}${s.inAllSearch(x.id)}', s.podcasts].join(','),
    );
    final scope = '$list $chosen';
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
    // A chip that was switched off gives way to All, and the search is made
    // again for the sources there are now.
    final gone = !_filterEnabled(_filter);
    final changed = _scope != null && _scope != scope;
    _scope = scope;
    if (gone || changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (gone) setState(() => _filter = SearchFilter.all);
        if (_query.isNotEmpty) _run(_query, force: true);
      });
    }
    final local = offline ? [..._libraryMatches(context), ..._episodeMatches(context)] : const <Track>[];
    final grouped = context.select<SettingsService, bool>((s) => s.searchChips == 'groups');
    // The kinds are under All already: only the one opened there with "See all"
    // has a chip, to show where you are.
    bool shown(SearchFilter f) => !grouped || f == SearchFilter.all || f == filter || _sourcesOf(f) != null || f == SearchFilter.podcasts;
    final chips = [
      for (final (f, label) in [
        (SearchFilter.all, tr('All')),
        (SearchFilter.songs, tr('Songs')),
        (SearchFilter.albums, tr('Albums')),
        (SearchFilter.playlists, tr('Playlists')),
        (SearchFilter.catalog, tr('Catalog')),
        (SearchFilter.independent, tr('Independent')),
        (SearchFilter.games, tr('Game OSTs')),
        // The sources, in the order you arranged them in Settings.
        ...context.read<SettingsService>().inSourceOrder(const [
          (SearchFilter.saavn, 'Saavn'),
          (SearchFilter.youtube, 'YouTube Music'),
          (SearchFilter.soundcloud, 'SoundCloud'),
          (SearchFilter.musify, 'Musify'),
          (SearchFilter.archive, 'Archive'),
          (SearchFilter.khinsider, 'KHInsider'),
          (SearchFilter.zophar, "Zophar's Domain"),
          (SearchFilter.bandcamp, 'Bandcamp'),
          (SearchFilter.audius, 'Audius'),
          (SearchFilter.mailru, 'Mail.ru'),
          (SearchFilter.listenfree, 'ListenFree'),
          (SearchFilter.hifi, 'HiFi'),
          (SearchFilter.netease, 'NetEase/Kugou'),
        ], (chip) => chip.$1.name),
        (SearchFilter.podcasts, tr('Podcasts')),
      ])
        if (_filterEnabled(f) && shown(f)) (f, label),
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
          child: Row(children: [Expanded(child: TextFieldTapRegion(
            onTapInside: (_) => _clickedAway = false,
            onTapUpOutside: (_) {
              if (_clickedAway) _focus.unfocus();
              _clickedAway = false;
            },
            child: SearchBar(
            controller: _controller,
            focusNode: _focus,
            onTapOutside: _mouse ? (_) => _clickedAway = true : null,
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
              // Like the camera in Spotify's search.
              if (_controller.text.isEmpty && JamQrScanner.supported)
                IconButton(
                  tooltip: tr('Scan an Arion code'),
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  onPressed: _scan,
                ),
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
              if (offline && SongCode.decode(v) == null && jamCodeIn(v) == null) {
                await _run(v, remember: true);
                return;
              }
              // A pasted music or playlist link opens directly, like Spotify.
              if (PlaylistCode.decode(v) != null || ArionServer.shortLink(v) != null) {
                await openPlaylistCode(context, v);
                return;
              }
              if (jamCodeIn(v) != null || SongCode.decode(v) != null || MusicLink.parse(v) != null || DirectLink.isAudio(v) || PlaylistImport.isSongLink(v) || PlaylistImport.isAlbumLink(v) || PlaylistImport.isArtistLink(v) || PlaylistImport.isShortLink(v) || SongLink.handles(v) || PodcastLink.parse(v) != null || PlaylistUpload.isLink(v)) {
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
              // Any other link: tried on the sites yt-dlp knows.
              if (SiteLink.parse(v) != null) {
                await openSiteLink(context, v);
                return;
              }
              _run(v, remember: true);
            },
            elevation: const WidgetStatePropertyAll(0),
            backgroundColor: WidgetStatePropertyAll(
              scheme.surfaceContainerHigh,
            ),
          ))),
          if (_browsingRecent) TextButton(onPressed: _cancelSearch, child: Text(tr('Cancel'))),
          ]),
        ),
        if (!offline && _query.isNotEmpty)
          SizedBox(
            height: 40,
            child: ChipRow(
              chips: chips,
              selected: filter,
              onSelected: _select,
              padding: const EdgeInsets.symmetric(horizontal: 16),
            ),
          ),
        if (!offline && _stillSearching(filter)) const LinearProgressIndicator(minHeight: 2),
        // Keyed by filter so each view starts at the top.
        Expanded(
          child: offline
              ? (_query.isEmpty
                    ? _beforeSearching(context)
                    : local.isEmpty
                    ? Center(child: Text(tr('No songs found')))
                    : _songList(local))
              : SwipeChips(
                  chips: chips,
                  selected: filter,
                  onSelected: _select,
                  // The chips only show once something is searched.
                  enabled: _query.isNotEmpty,
                  child: KeyedSubtree(
                    key: ValueKey(filter),
                    child: _query.isEmpty
                        ? _beforeSearching(context)
                        : _results(context, filter),
                  ),
                ),
        ),
      ],
    );
  }

  /// Source chips only for sources that are switched on, and either each on
  /// its own or in groups.
  bool _filterEnabled(SearchFilter f, {bool listen = true}) {
    bool setting(bool Function(SettingsService) read) =>
        listen ? context.select<SettingsService, bool>(read) : read(context.read<SettingsService>());
    if (f == SearchFilter.podcasts) return setting((s) => s.podcasts);
    final ids = _sourcesOf(f);
    if (ids == null) return true;
    return setting((s) =>
        (f == SearchFilter.archive || searchGroups.containsKey(f) == (s.searchChips == 'groups')) && ids.any(s.sourceEnabled));
  }

  // ---------- empty state ----------
  /// Moods and genres until you click the search bar; then your recent searches.
  Widget _beforeSearching(BuildContext context) {
    // The bar stays clicked while something in this list is.
    final recent = TextFieldTapRegion(child: _browse(context));
    final shown = context.select<SettingsService, bool>((s) => s.searchCategories && !s.offlineMode && s.sourceEnabled('youtube'));
    final youtube = context.read<List<OnlineSource>>().whereType<YouTubeMusicSource>().firstOrNull;
    if (!shown || youtube == null) return recent;
    return ListenableBuilder(
      listenable: _focus,
      builder: (context, _) =>
          _focus.hasFocus || _browsingRecent ? recent : BrowseCategories(source: youtube, fallback: recent),
    );
  }

  Widget _browse(BuildContext context) {
    final settings = context.watch<SettingsService>();
    final recent = settings.recentSearches;
    var opened = settings.recentItems;
    // Switched off, podcasts stay in the history but aren't shown.
    if (!settings.podcasts) {
      opened = [
        for (final i in opened)
          if (!(i.result?.podcast ?? false) && !(i.track?.isPodcast ?? false)) i,
      ];
    }
    // Offline, only the songs that are on this device.
    if (settings.offlineMode) {
      final user = context.watch<UserLibrary?>();
      opened = [
        for (final i in opened)
          if (i.track case final t? when user?.playableFileForDisplay(RecentItemTile.current(context, t)) != null) i,
      ];
    }
    final scheme = Theme.of(context).colorScheme;
    if (recent.isEmpty && opened.isEmpty) {
      if (settings.offlineMode) return Center(child: Text(tr('Search your library')));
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
        for (final item in opened) RecentItemTile(key: ValueKey(item.key), item: item),
        for (final r in recent)
          ListTile(
            leading: const Icon(Icons.history_rounded),
            title: Text(r),
            trailing: IconButton(tooltip: tr('Remove'), icon: const Icon(Icons.close_rounded), onPressed: () => settings.removeRecentSearch(r)),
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
  /// Whether what [filter] shows is still on its way: on a source's or a group's
  /// view only those sources count, and podcasts have their own.
  bool _stillSearching(SearchFilter filter) {
    if (filter == SearchFilter.podcasts) return false;
    final ids = _sourcesOf(filter);
    return ids == null ? _loading : ids.any((id) => (_outstanding[id] ?? 0) > 0);
  }

  Widget _searching([String? text]) => Center(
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
          text ?? tr('Searching…'),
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
        _playlists.isEmpty;
    final combined = _sourcesOf(filter) == null && filter != SearchFilter.podcasts;
    if (combined && _loading && nothing) return _searching();
    if (combined &&
        !_loading &&
        _songs.isEmpty &&
        _albums.isEmpty &&
        _artists.isEmpty &&
        _playlists.isEmpty &&
        // "year:" and the like may only be answered by your own songs.
        !(filter == SearchFilter.all && !FieldQuery(_query).isEmpty && _libraryMatches(context).isNotEmpty)) {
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
        return ListView(children: [PodcastSearchRow(key: ValueKey(_reloads), query: _query, onOpen: _opened, heading: _heading(tr('Podcasts')), orElse: SizedBox(height: 240, child: none))]);
      }
      return none;
    }
    return switch (filter) {
      SearchFilter.all => _all(context),
      SearchFilter.songs =>
        _songs.isNotEmpty
            ? _songList(_preferOwn(context, _songs))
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
      SearchFilter.podcasts => PodcastSearchResults(key: ValueKey(_reloads), query: _query, onOpen: _opened),
      _ => _sourceView(context, filter),
    };
  }

  void _playSong(Track t, List<Track> list) {
    final player = context.read<PlayerService>();
    final settings = context.read<SettingsService>();
    final from = tr('Search: {0}', [_query]);
    settings.addRecentItem(RecentItem.song(t));
    if (settings.queueSearchResults) {
      player.playQueue(list, start: list.indexOf(t), from: from);
      return;
    }
    // Like Spotify: only this song, not the other results.
    player.playQueue([t], from: from);
  }

  /// Keeps an artist, album, playlist or show among the recent searches.
  void _opened(String source, OnlineResult result) =>
      context.read<SettingsService>().addRecentItem(RecentItem.page(source, result));

  Widget _songList(List<Track> songs) => SongSelection(
    tracks: songs,
    child: ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: songs.length,
      itemBuilder: (context, i) =>
          TrackTile(track: songs[i], onTap: () => _playSong(songs[i], songs)),
    ),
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
    context.select((LyricsService? l) => l?.searchRevision);
    if (FieldQuery(_query).years.isNotEmpty) context.select((LibraryService _) => YearLookup.shared?.revision);
    if (FieldQuery(_query).genres.isNotEmpty) context.select((LibraryService _) => GenreLookup.shared?.revision);
    return context.read<LibraryService>().search(_query);
  }

  /// Downloaded episodes, which aren't among your songs.
  List<Track> _episodeMatches(BuildContext context) {
    if (!FieldQuery(_query).isEmpty || !context.read<SettingsService>().podcasts) return const [];
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final user = context.read<LibraryService>().user;
    return [
      for (final t in user.downloadedEpisodes)
        if ([t.title, t.album, t.artist].any((text) => text.toLowerCase().contains(q))) t,
    ];
  }

  LibrarySongLookup? _ownFiles;
  int? _ownFilesRevision;

  /// [songs] as they are played: your own file where you have one. Not in a
  /// source's own view, which shows that source's copy.
  List<Track> _preferOwn(BuildContext context, List<Track> songs) {
    final revision = context.select((LibraryService library) => library.contentRevision);
    if (revision != _ownFilesRevision) {
      _ownFilesRevision = revision;
      final library = context.read<LibraryService>();
      _ownFiles = librarySongLookup(library.ownFiles, hasFile: (_) => true, isLiked: library.user.isLiked);
    }
    final user = context.read<LibraryService>().user;
    return preferOwnFiles(songs, _ownFiles!, keep: user.isLiked, onMatch: (own, online) {
      // So your file has a link to copy and can be shared. Not while building.
      final link = songLink(online);
      if (link != null && user.ownLink(own.id) == null) scheduleMicrotask(() => user.noteOwnLink(own.id, link));
      if (!user.hasOwnCopy(own.id)) scheduleMicrotask(() => user.noteOwnCopy(own.id, online));
    });
  }

  Widget _all(BuildContext context) {
    final found = _preferOwn(context, _songs);
    // An artist whose name is exactly the query beats any song (like Spotify).
    final topArtist = _artists
        .where((a) => relevance(FieldQuery(_query).plain, a.result.title, '') == 100)
        .firstOrNull;
    final top = topArtist == null ? found.firstOrNull : null;
    // Not listed a second time below what already shows it.
    final shown = {for (final t in found.take(top == null ? 8 : 9)) t.id};
    final inLibrary = _libraryMatches(context).where((t) => !shown.contains(t.id)).take(4).toList();
    final scheme = Theme.of(context).colorScheme;
    return SongSelection(tracks: [...found, ...inLibrary], child: ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _errorBanner(context),
        if (topArtist != null) ...[
          _heading(tr('Top result')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Card(
              elevation: 0,
              color: scheme.surfaceContainerHigh,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  _opened(topArtist.source.id, topArtist.result);
                  openOnce(
                    Navigator.of(context),
                    artistPageKey(topArtist.result.title),
                    (_) => ArtistPage(
                      artist: topArtist.result,
                      source: topArtist.source,
                    ),
                  );
                },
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
          _heading(tr('Top result')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Card(
              elevation: 0,
              color: scheme.surfaceContainerHigh,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _playSong(top, found),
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
                        onPressed: () => _playSong(top, found),
                        icon: const Icon(Icons.play_arrow_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        if (found.length > (top == null ? 0 : 1)) ...[
          _heading(
            tr('Songs'),
            onMore: () => setState(() => _filter = SearchFilter.songs),
          ),
          for (final t in found.skip(top == null ? 0 : 1).take(8))
            TrackTile(track: t, onTap: () => _playSong(t, found)),
        ],
        if (_artists.isNotEmpty) ...[
          _heading(tr('Artists')),
          CardRow(
            height: 200,
            width: 140,
            children: [
              for (final a in _artists.take(12))
                ArtistCard(result: a.result, source: a.source, onOpen: () => _opened(a.source.id, a.result)),
            ],
          ),
        ],
        if (_albums.isNotEmpty) ...[
          _heading(
            tr('Albums'),
            onMore: () => setState(() => _filter = SearchFilter.albums),
          ),
          CardRow(
            children: [
              for (final a in _albums.take(24))
                CollectionCard(result: a.result, source: a.source, onOpen: () => _opened(a.source.id, a.result)),
            ],
          ),
        ],
        if (_playlists.isNotEmpty) ...[
          _heading(tr('Playlists')),
          CardRow(
            children: [
              for (final a in _playlists.take(24))
                CollectionCard(result: a.result, source: a.source, onOpen: () => _opened(a.source.id, a.result)),
            ],
          ),
        ],
        if (_podcastsInAll && FieldQuery(_query).isEmpty)
          PodcastSearchRow(
            key: ValueKey(_reloads),
            query: _query,
            onOpen: _opened,
            heading: _heading(tr('Podcasts'), onMore: () => setState(() => _filter = SearchFilter.podcasts)),
          ),
        if (inLibrary.isNotEmpty) ...[
          _heading(tr('In your library')),
          for (final t in inLibrary)
            TrackTile(track: t, onTap: () => _playSong(t, inLibrary)),
        ],
      ],
    ));
  }

  /// What one source has, or the sources of a group together.
  Widget _sourceView(BuildContext context, SearchFilter filter) {
    final ids = _sourcesOf(filter)!;
    final group = searchGroups.containsKey(filter);
    final sources = [for (final s in _sources) if (ids.contains(s.id)) s];
    if (sources.isEmpty) return _all(context);
    final extras = [for (final s in sources) ?_extra[s.id]];
    final asked = FieldQuery(_query).plain;
    // Sources asked later than the rest are sorted in among them.
    List<T> together<T>(List<T> found, List<T> Function(_CachedSearch) more, String Function(T) source, (String, String) Function(T)? fields) {
      final lists = [
        [for (final x in found) if (ids.contains(source(x))) x],
        for (final extra in extras) [for (final x in more(extra)) if (ids.contains(source(x))) x],
      ];
      final all = interleave(lists);
      return !group || extras.isEmpty || fields == null ? all : rank(asked, all, fields, catalog: (x) => catalogSources.contains(source(x)));
    }

    String from(_AlbumHit a) => a.source.id;
    final found = together(_songs, (e) => e.songs, (t) => t.origin.name, (t) => (t.title, t.artist));
    final songs = group ? _preferOwn(context, found) : found;
    final albums = together(_albums, (e) => e.albums, from, (a) => (a.result.title, a.result.subtitle));
    final artists = together(_artists, (e) => e.artists, from, (a) => (a.result.title, ''));
    final playlists = together(_playlists, (e) => e.playlists, from, null);
    final errors = {for (final s in sources) s.name: ?_errors[s.name]};
    final searching = _stillSearching(filter);
    final offer = sources.any((s) => s.id == 'khinsider') && context.select<KhinsiderSongs?, bool>((s) => s != null && !s.ready);
    if (songs.isEmpty &&
        albums.isEmpty &&
        artists.isEmpty &&
        playlists.isEmpty) {
      if (searching) return _searching(sources.length > 1 ? null : tr('Searching {0}…', [sources.single.name]));
      final none = Center(
        child: Text(
          errors.isNotEmpty
              ? tr('Search failed: {0}', [group ? [for (final e in errors.entries) '${e.key}: ${e.value}'].join('\n') : errors.values.first])
              : group
              ? tr('No results for “{0}”', [_query])
              : tr('No results on this source'),
          textAlign: TextAlign.center,
        ),
      );
      return offer ? Column(children: [const KhinsiderSongsTile(), Expanded(child: none)]) : none;
    }
    return SongSelection(tracks: songs, child: CustomScrollView(
      slivers: [
        SliverList.list(
          children: [
            if (group && !searching && errors.isNotEmpty) SourceErrors(errors: errors),
            if (artists.isNotEmpty) ...[
              _heading(tr('Artists')),
              CardRow(
                height: 200,
                width: 140,
                children: [
                  for (final a in artists)
                    ArtistCard(result: a.result, source: a.source, onOpen: () => _opened(a.source.id, a.result)),
                ],
              ),
            ],
            if (albums.isNotEmpty) ...[
              _heading(
                filter == SearchFilter.archive ? tr('Collections') : tr('Albums'),
              ),
              CardRow(
                children: [
                  for (final a in albums)
                    CollectionCard(
                      result: a.result,
                      source: a.source,
                      showSource: sources.length > 1,
                      onOpen: () => _opened(a.source.id, a.result),
                    ),
                ],
              ),
            ],
            if (playlists.isNotEmpty) ...[
              _heading(tr('Playlists')),
              CardRow(
                children: [
                  for (final a in playlists)
                    CollectionCard(
                      result: a.result,
                      source: a.source,
                      showSource: sources.length > 1,
                      onOpen: () => _opened(a.source.id, a.result),
                    ),
                ],
              ),
            ],
            if (songs.isNotEmpty || offer) _heading(tr('Songs')),
            if (offer) const KhinsiderSongsTile(),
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
    ));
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
        CollectionCard(result: _albums[i].result, source: _albums[i].source, onOpen: () => _opened(_albums[i].source.id, _albums[i].result)),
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
      onOpen: () => _opened(_playlists[i].source.id, _playlists[i].result),
    ),
  );
}
