import '../audio_lab_page.dart';
import '../saved_episodes.dart';
import '../widgets/findable.dart';
import '../widgets/reload.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';


import '../../services/file_sync.dart';
import '../../services/jam.dart';
import '../../services/library.dart';
import '../../services/user_library.dart';
import '../collection_page.dart';
import '../jam_page.dart';
import '../podcast_pages.dart';
import '../../services/settings.dart';
import '../../services/recap_playlist.dart';
import '../recap_page.dart';
import '../sync_page.dart';
import '../playlist_actions.dart';
import '../playlist_import_page.dart';
import '../playlist_page.dart';
import '../smart_playlists.dart';
import '../widgets/track_actions.dart';
import 'albums_tab.dart';
import 'genres_tab.dart';
import 'radio_tab.dart';
import 'songs_tab.dart';
import '../../l10n/tr.dart';
import '../widgets/audio_lab_icon.dart';

enum LibraryView { playlists, albums, artists, genres, songs, stations, podcasts }

class LibraryTab extends StatefulWidget {
  const LibraryTab({super.key, required this.onGoSearch});
  final VoidCallback onGoSearch;

  @override
  State<LibraryTab> createState() => _LibraryTabState();
}

class _LibraryTabState extends State<LibraryTab> {
  LibraryView view = LibraryView.playlists;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void dispose() {
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  static Map<LibraryView, String> get labels => {
    LibraryView.playlists: tr('Playlists'),
    LibraryView.albums: tr('Albums'),
    LibraryView.artists: tr('Artists'),
    LibraryView.genres: tr('Genres'),
    LibraryView.songs: tr('Songs'),
    LibraryView.stations: tr('Stations'),
    LibraryView.podcasts: tr('Podcasts'),
  };

  @override
  Widget build(BuildContext context) {
    final podcasts = context.select<SettingsService, bool>((s) => s.podcasts);
    // Switched off while showing: fall back to the first list.
    final shown = !podcasts && view == LibraryView.podcasts ? LibraryView.playlists : view;
    return Reloadable(onReload: () => rescanLibrary(context), child: Column(
      children: [
        SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            children: [
              for (final v in LibraryView.values)
                if (v != LibraryView.podcasts || podcasts)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(labels[v]!),
                    selected: shown == v,
                    onSelected: (_) => setState(() {
                      view = v;
                      _search.clear();
                    }),
                  ),
                ),
            ],
          ),
        ),
        if (shown != LibraryView.stations && shown != LibraryView.podcasts)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Findable(
                    onFind: () {
                      _searchFocus.requestFocus();
                      _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
                    },
                    child: SizedBox(
                    height: 40,
                    child: TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        hintText: tr('Search in your library'),
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close_rounded, size: 18),
                                onPressed: () => setState(_search.clear),
                              ),
                        isDense: true,
                        filled: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  )),
                ),
                if (shown == LibraryView.albums) ...[
                  const SizedBox(width: 8),
                  Builder(builder: (context) {
                    final settings = context.watch<SettingsService>();
                    return FilterChip(
                      label: Text(tr('Added only')),
                      tooltip: tr('Only albums you added to your library'),
                      selected: settings.albumsAddedOnly,
                      onSelected: (v) => settings.albumsAddedOnly = v,
                    );
                  }),
                ],
                if (shown == LibraryView.artists) ...[
                  const SizedBox(width: 8),
                  Builder(builder: (context) {
                    final settings = context.watch<SettingsService>();
                    return FilterChip(
                      label: Text(tr('Followed only')),
                      tooltip: tr('Only artists you follow'),
                      selected: settings.artistsFollowedOnly,
                      onSelected: (v) => settings.artistsFollowedOnly = v,
                    );
                  }),
                ],
              ],
            ),
          ),
        Expanded(
          child: switch (shown) {
            LibraryView.playlists => _Playlists(onGoSearch: widget.onGoSearch, query: _search.text),
            LibraryView.albums => AlbumsTab(onGoOnline: widget.onGoSearch, query: _search.text),
            LibraryView.artists => AlbumsTab(
              onGoOnline: widget.onGoSearch,
              artists: true,
              query: _search.text,
            ),
            LibraryView.genres => GenresTab(onGoOnline: widget.onGoSearch, query: _search.text),
            LibraryView.songs => SongsTab(onGoOnline: widget.onGoSearch, query: _search.text),
            LibraryView.stations => const _Stations(),
            LibraryView.podcasts => PodcastsLibraryView(onGoSearch: widget.onGoSearch),
          },
        ),
      ],
    ));
  }
}

/// Radio stations saved with ♡.
class _Stations extends StatelessWidget {
  const _Stations();

  @override
  Widget build(BuildContext context) {
    final stations = context.watch<UserLibrary>().stations;
    final scheme = Theme.of(context).colorScheme;
    if (stations.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            Text(
              tr('Tap ♡ on a radio station to save it here.'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.push(context, RadioTab.route()),
              icon: const Icon(Icons.radio_rounded),
              label: Text(tr('Find stations')),
            ),
          ],
        ),
      );
    }
    final list = List.of(stations);
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: list.length,
      itemBuilder: (_, i) =>
          StationTile(stations: list, index: i, from: tr('Your stations')),
    );
  }
}

const likedGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Color(0xFF5B3FD9), Color(0xFFB98CF5)],
);

void openLikedSongs(BuildContext context) => Navigator.push(
  context,
  MaterialPageRoute(
    builder: (_) => Selector<LibraryService, int>(
      selector: (_, library) => library.metadataRevision,
      builder: (context, _, _) => CollectionPage(
        title: tr('Liked Songs'),
        subtitle: tr('Your library'),
        tracks: context.read<LibraryService>().likedForView,
        icon: Icons.favorite_rounded,
        gradient: likedGradient,
        isLikedSongs: true,
      ),
    ),
  ),
);

class _Playlists extends StatelessWidget {
  const _Playlists({required this.onGoSearch, this.query = ''});
  final VoidCallback onGoSearch;
  final String query;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final scheme = Theme.of(context).colorScheme;
    final q = query.trim().toLowerCase();
    final playlists = [
      for (final p in user.orderedPlaylists)
        if (q.isEmpty || p.name.toLowerCase().contains(q)) p,
    ];
    return CustomScrollView(
      slivers: [
        if (q.isEmpty || tr('Liked Songs').toLowerCase().contains(q))
        SliverToBoxAdapter(
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 4,
            ),
            leading: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                gradient: likedGradient,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.favorite_rounded, color: Colors.white),
            ),
            title: Text(
              tr('Liked Songs'),
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              tr('Playlist • {0}', [songCountText(user.likedIds.length)]),
            ),
            onTap: () => openLikedSongs(context),
          ),
        ),
        SliverToBoxAdapter(child: SmartPlaylistTiles(query: q)),
        if (q.isEmpty) const SliverToBoxAdapter(child: SavedEpisodesTile(whenEmpty: false)),
        // Folders first. A search lists every matching playlist, foldered or not.
        if (q.isEmpty)
          SliverList.builder(
            itemCount: user.folders.length,
            itemBuilder: (context, i) {
              final folder = user.folders[i];
              return _FolderTile(
                key: ValueKey(folder.id),
                folder: folder,
                playlists: [for (final p in playlists) if (p.folder == folder.id) p],
              );
            },
          ),
        SliverList.list(
          children: [
            for (final pl in playlists)
              if (q.isNotEmpty || user.folderOf(pl) == null) _PlaylistRow(playlist: pl),
          ],
        ),
        SliverList.list(
          children: [
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.add_rounded),
              ),
              title: Text(tr('Create playlist')),
              onTap: () async {
                final name = await askName(context);
                if (name != null && name.trim().isNotEmpty) {
                  user.createPlaylist(name);
                }
              },
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.move_to_inbox_rounded),
              ),
              title: Text(tr('Import a playlist')),
              subtitle: Text(tr('From Spotify, Deezer, Apple Music or a file')),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const PlaylistImportPage()),
              ),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.wifi_tethering_rounded),
              ),
              title: Text(tr('Jam')),
              subtitle: Text(switch (context.select((JamService j) => j.role)) {
                JamRole.host => tr('Your Jam is on'),
                JamRole.guest => tr('You are in a Jam'),
                JamRole.off => tr('Listen together with people nearby'),
              }),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const JamPage())),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.sync_alt_rounded),
              ),
              title: Text(tr('Sync')),
              subtitle: Text(
                context.select((FileSyncService s) => s.sharing)
                    ? tr('Sharing your music')
                    : tr('Keep your devices up to date over Wi-Fi'),
              ),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const SyncPage())),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Center(child: AudioLabIcon()),
              ),
              title: Text(tr('Audio Lab')),
              subtitle: Text(tr('Make your own versions of songs')),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AudioLabPage())),
            ),
            // Only in December, like Spotify's Wrapped.
            if (RecapPlaylist.isSeason(
              DateTime.now(),
              history: context.select((SettingsService s) => s.recordHistory),
              smart: context.select((SettingsService s) => s.smartPlaylists),
            ))
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              leading: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.celebration_outlined),
              ),
              title: Text(tr('Yearly Recap')),
              subtitle: Text(tr('Your year in music')),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RecapPage())),
            ),
            if (user.likedIds.isEmpty && user.playlists.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  children: [
                    Text(
                      tr('Tap ♡ on any song to save it to your library.'),
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: onGoSearch,
                      icon: const Icon(Icons.search_rounded),
                      label: Text(tr('Find music')),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 16),
          ],
        ),
      ],
    );
  }
}

class _PlaylistRow extends StatelessWidget {
  const _PlaylistRow({required this.playlist, this.inFolder = false});
  final Playlist playlist;
  final bool inFolder;

  @override
  Widget build(BuildContext context) {
    final pl = playlist;
    return GestureDetector(
      onSecondaryTapUp: (d) => showPlaylistMenu(context, pl, at: d.globalPosition),
      child: ListTile(
        contentPadding: EdgeInsets.fromLTRB(inFolder ? 40 : 16, 4, 16, 4),
        leading: PlaylistCover(playlist: pl, size: 48),
        title: Text(pl.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(tr('Playlist • {0}', [songCountText(pl.trackIds.length)])),
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl))),
        trailing: pl.pinned
            ? Icon(Icons.push_pin_rounded, size: 18, color: Theme.of(context).colorScheme.primary, semanticLabel: tr('Pinned'))
            : null,
        onLongPress: () => showPlaylistMenu(context, pl),
      ),
    );
  }
}

/// A folder row; tapping it shows or hides its playlists.
class _FolderTile extends StatefulWidget {
  const _FolderTile({super.key, required this.folder, required this.playlists});
  final PlaylistFolder folder;
  final List<Playlist> playlists;

  @override
  State<_FolderTile> createState() => _FolderTileState();
}

class _FolderTileState extends State<_FolderTile> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onSecondaryTapUp: (d) => showFolderMenu(context, widget.folder, at: d.globalPosition),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            leading: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.folder_rounded),
            ),
            title: Text(widget.folder.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(tr('Folder • {0}', [playlistCountText(widget.playlists.length)])),
            trailing: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
            onTap: () => setState(() => open = !open),
            onLongPress: () => showFolderMenu(context, widget.folder),
          ),
        ),
        if (open)
          for (final pl in widget.playlists) _PlaylistRow(playlist: pl, inFolder: true),
      ],
    );
  }
}
