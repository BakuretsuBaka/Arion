import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/track.dart';
import '../../services/library.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../sources/source.dart';
import '../collection_page.dart';
import '../widgets/artwork.dart';
import '../widgets/track_actions.dart';
import '../widgets/track_tile.dart';

enum SearchFilter { all, songs, albums, web }

class _AlbumHit {
  _AlbumHit(this.result, this.source);
  final OnlineResult result;
  final OnlineSource source;
}

/// One search box over every source — Spotify style.
class SearchTab extends StatefulWidget {
  const SearchTab({super.key});

  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab> with AutomaticKeepAliveClientMixin {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  SearchFilter _filter = SearchFilter.all;
  String _query = '';
  int _generation = 0;

  bool _loading = false;
  List<Track> _songs = [];
  List<_AlbumHit> _albums = [];
  List<(OnlineResult, OnlineSource)> _web = [];
  final Map<String, String> _errors = {};

  List<OnlineSource> get _sources => context.read<List<OnlineSource>>();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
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

  Future<void> _run(String raw, {bool remember = false}) async {
    final q = raw.trim();
    if (q == _query && !remember) return;
    _query = q;
    final gen = ++_generation;
    if (q.isEmpty) {
      setState(() {
        _songs = [];
        _albums = [];
        _web = [];
        _errors.clear();
      });
      return;
    }
    if (remember) context.read<SettingsService>().addRecentSearch(q);
    setState(() {
      _loading = true;
      _errors.clear();
    });

    Future<T> guard<T>(OnlineSource s, Future<T> f, T empty) async {
      try {
        return await f;
      } catch (e) {
        _errors[s.name] = '$e';
        return empty;
      }
    }

    final streamable = _sources.where((s) => s.streamable).toList();
    final web = _sources.where((s) => !s.streamable).toList();
    final songFutures = [for (final s in streamable) guard(s, s.search(q), <OnlineResult>[])];
    final albumFutures = [
      for (final s in streamable) guard(s, s.searchAlbums(q).then((r) => [for (final x in r) _AlbumHit(x, s)]), <_AlbumHit>[]),
    ];
    final webFutures = [
      for (final s in web) guard(s, s.search(q).then((r) => [for (final x in r) (x, s)]), <(OnlineResult, OnlineSource)>[]),
    ];

    final songs = (await Future.wait(songFutures))
        .expand((r) => r)
        .where((r) => r.kind == ResultKind.track && r.track != null)
        .map((r) => r.track!)
        .toList();
    final albums = (await Future.wait(albumFutures)).expand((r) => r).toList();
    final webHits = (await Future.wait(webFutures)).expand((r) => r).toList();
    if (!mounted || gen != _generation) return;
    setState(() {
      _songs = songs;
      _albums = albums;
      _web = webHits;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: SearchBar(
          controller: _controller,
          focusNode: _focus,
          hintText: 'What do you want to listen to?',
          leading: const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.search_rounded)),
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
          onSubmitted: (v) => _run(v, remember: true),
          elevation: const WidgetStatePropertyAll(0),
          backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        ),
      ),
      if (_query.isNotEmpty)
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final (f, label) in [
                (SearchFilter.all, 'All'),
                (SearchFilter.songs, 'Songs'),
                (SearchFilter.albums, 'Albums'),
                (SearchFilter.web, 'Musify & Lucida'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(label), selected: _filter == f, onSelected: (_) => setState(() => _filter = f)),
                ),
            ],
          ),
        ),
      if (_loading) const LinearProgressIndicator(minHeight: 2),
      Expanded(child: _query.isEmpty ? _browse(context) : _results(context)),
    ]);
  }

  // ---------- empty state ----------
  static const _genres = [
    ('Pop', Color(0xFFE8115B)),
    ('Hip-Hop', Color(0xFFBA5D07)),
    ('Bollywood', Color(0xFF8D67AB)),
    ('Lo-fi', Color(0xFF477D95)),
    ('Rock', Color(0xFFE91429)),
    ('Jazz', Color(0xFF0D73EC)),
    ('Classical', Color(0xFF7D4B32)),
    ('EDM', Color(0xFF148A08)),
    ('Punjabi', Color(0xFFDC148C)),
    ('Indie', Color(0xFF503750)),
    ('K-Pop', Color(0xFFE1118C)),
    ('Old radio', Color(0xFF777777)),
  ];

  Widget _browse(BuildContext context) {
    final settings = context.watch<SettingsService>();
    final recent = settings.recentSearches;
    final text = Theme.of(context).textTheme;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      if (recent.isNotEmpty) ...[
        Row(children: [
          Text('Recent searches', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const Spacer(),
          TextButton(onPressed: settings.clearRecentSearches, child: const Text('Clear')),
        ]),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final r in recent)
            ActionChip(
              avatar: const Icon(Icons.history_rounded, size: 18),
              label: Text(r),
              onPressed: () {
                _controller.text = r;
                _run(r, remember: true);
              },
            ),
        ]),
        const SizedBox(height: 24),
      ],
      Text('Browse all', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 12),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 220, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.8),
        itemCount: _genres.length,
        itemBuilder: (context, i) {
          final (name, color) = _genres[i];
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              _controller.text = name;
              _run(name, remember: true);
            },
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(12)),
              alignment: Alignment.topLeft,
              child: Text(name, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
            ),
          );
        },
      ),
    ]);
  }

  // ---------- results ----------
  Widget _results(BuildContext context) {
    if (!_loading && _songs.isEmpty && _albums.isEmpty && _web.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _errors.isEmpty ? 'No results for “$_query”' : 'Search failed: ${_errors.entries.map((e) => '${e.key}: ${e.value}').join('\n')}',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return switch (_filter) {
      SearchFilter.all => _all(context),
      SearchFilter.songs => _songList(_songs),
      SearchFilter.albums => _albumGrid(context),
      SearchFilter.web => _webList(context),
    };
  }

  void _playSong(Track t, List<Track> list) => context.read<PlayerService>().playQueue(list, start: list.indexOf(t));

  Widget _songList(List<Track> songs) => ListView.builder(
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: songs.length,
        itemBuilder: (context, i) => TrackTile(track: songs[i], onTap: () => _playSong(songs[i], songs)),
      );

  Widget _heading(String s, {VoidCallback? onMore}) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
        child: Row(children: [
          Text(s, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const Spacer(),
          if (onMore != null) TextButton(onPressed: onMore, child: const Text('See all')),
        ]),
      );

  Widget _all(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final inLibrary = lib.search(_query).take(4).toList();
    final top = _songs.firstOrNull;
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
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
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(children: [
                  Artwork(url: top.artUrl, size: 96, radius: 12),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(top.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      Text('Song • ${top.artist}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                  LikeButton(track: top),
                  IconButton.filled(
                    iconSize: 30,
                    onPressed: () => _playSong(top, _songs),
                    icon: const Icon(Icons.play_arrow_rounded),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ],
      if (_songs.length > 1) ...[
        _heading('Songs', onMore: () => setState(() => _filter = SearchFilter.songs)),
        for (final t in _songs.skip(1).take(5)) TrackTile(track: t, onTap: () => _playSong(t, _songs)),
      ],
      if (_albums.isNotEmpty) ...[
        _heading('Albums', onMore: () => setState(() => _filter = SearchFilter.albums)),
        SizedBox(
          height: 222,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: _albums.length.clamp(0, 20),
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (context, i) => SizedBox(width: 160, child: _AlbumCard(hit: _albums[i])),
          ),
        ),
      ],
      if (inLibrary.isNotEmpty) ...[
        _heading('In your library'),
        for (final t in inLibrary) TrackTile(track: t, onTap: () => _playSong(t, inLibrary)),
      ],
      if (_web.isNotEmpty)
        ListTile(
          leading: const Icon(Icons.public_rounded),
          title: Text('${_web.where((w) => w.$2.id == 'musify').length} more on Musify, plus Lucida'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => setState(() => _filter = SearchFilter.web),
        ),
    ]);
  }

  Widget _albumGrid(BuildContext context) => GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 200, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 0.72),
        itemCount: _albums.length,
        itemBuilder: (context, i) => _AlbumCard(hit: _albums[i]),
      );

  Widget _webList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Text('These open on the source website.', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
      ),
      for (final (r, s) in _web)
        ListTile(
          leading: r.artUrl == null
              ? CircleAvatar(radius: 25, child: Icon(s.icon))
              : Artwork(url: r.artUrl, size: 50, radius: 10),
          title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text([s.name, r.subtitle].where((x) => x.isNotEmpty).join(' • '), maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.open_in_new_rounded),
          onTap: r.pageUrl == null ? null : () => launchUrl(Uri.parse(r.pageUrl!), mode: LaunchMode.externalApplication),
        ),
    ]);
  }
}

class _AlbumCard extends StatelessWidget {
  const _AlbumCard({required this.hit});
  final _AlbumHit hit;

  @override
  Widget build(BuildContext context) {
    final r = hit.result;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CollectionPage(
            title: r.title,
            subtitle: r.subtitle.isEmpty ? hit.source.name : r.subtitle,
            artUrl: r.artUrl,
            loader: () => hit.source.expand(r),
            isAlbum: true,
          ),
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Artwork(url: r.artUrl, radius: 16, icon: Icons.album_rounded),
        const SizedBox(height: 8),
        Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(
          [r.subtitle, hit.source.name].where((s) => s.isNotEmpty).join(' • '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
        ),
      ]),
    );
  }
}
