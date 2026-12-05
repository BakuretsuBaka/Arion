import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart' show songCount;

import '../../services/library.dart';
import '../../services/user_library.dart';
import '../collection_page.dart';
import '../playlist_actions.dart';
import '../playlist_page.dart';
import '../widgets/track_actions.dart';
import 'albums_tab.dart';
import 'radio_tab.dart';
import 'songs_tab.dart';

enum LibraryView { playlists, albums, artists, songs, stations }

class LibraryTab extends StatefulWidget {
  const LibraryTab({super.key, required this.onGoSearch});
  final VoidCallback onGoSearch;

  @override
  State<LibraryTab> createState() => _LibraryTabState();
}

class _LibraryTabState extends State<LibraryTab> {
  LibraryView view = LibraryView.playlists;

  static const labels = {
    LibraryView.playlists: 'Playlists',
    LibraryView.albums: 'Albums',
    LibraryView.artists: 'Artists',
    LibraryView.songs: 'Songs',
    LibraryView.stations: 'Stations',
  };

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      SizedBox(
        height: 52,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          children: [
            for (final v in LibraryView.values)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(labels[v]!),
                  selected: view == v,
                  onSelected: (_) => setState(() => view = v),
                ),
              ),
          ],
        ),
      ),
      Expanded(
        child: switch (view) {
          LibraryView.playlists => _Playlists(onGoSearch: widget.onGoSearch),
          LibraryView.albums => AlbumsTab(onGoOnline: widget.onGoSearch),
          LibraryView.artists => AlbumsTab(onGoOnline: widget.onGoSearch, artists: true),
          LibraryView.songs => SongsTab(onGoOnline: widget.onGoSearch),
          LibraryView.stations => const _Stations(),
        },
      ),
    ]);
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
        child: Column(children: [
          Text('Tap ♡ on a radio station to save it here.', style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: () => Navigator.push(context, RadioTab.route()),
            icon: const Icon(Icons.radio_rounded),
            label: const Text('Find stations'),
          ),
        ]),
      );
    }
    final list = List.of(stations);
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: list.length,
      itemBuilder: (_, i) => StationTile(stations: list, index: i, from: 'Your stations'),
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
        builder: (_) => Consumer<LibraryService>(
          builder: (context, lib, _) => CollectionPage(
            title: 'Liked Songs',
            subtitle: 'Your library',
            tracks: lib.liked,
            icon: Icons.favorite_rounded,
            gradient: likedGradient,
            isLikedSongs: true,
          ),
        ),
      ),
    );

class _Playlists extends StatelessWidget {
  const _Playlists({required this.onGoSearch});
  final VoidCallback onGoSearch;

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.only(bottom: 16), children: [
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(gradient: likedGradient, borderRadius: BorderRadius.circular(12)),
          child: const Icon(Icons.favorite_rounded, color: Colors.white),
        ),
        title: const Text('Liked Songs', style: TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('Playlist • ${songCount(user.likedIds.length)}'),
        onTap: () => openLikedSongs(context),
      ),
      for (final pl in user.playlists.reversed)
        GestureDetector(
          onSecondaryTap: () => showPlaylistMenu(context, pl),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            leading: PlaylistCover(playlist: pl, size: 56),
            title: Text(pl.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('Playlist • ${songCount(pl.trackIds.length)}'),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl))),
            onLongPress: () => showPlaylistMenu(context, pl),
          ),
        ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
          child: const Icon(Icons.add_rounded),
        ),
        title: const Text('Create playlist'),
        onTap: () async {
          final name = await askName(context);
          if (name != null && name.trim().isNotEmpty) user.createPlaylist(name);
        },
      ),
      if (user.likedIds.isEmpty && user.playlists.isEmpty)
        Padding(
          padding: const EdgeInsets.all(32),
          child: Column(children: [
            Text('Tap ♡ on any song to save it to your library.', style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(onPressed: onGoSearch, icon: const Icon(Icons.search_rounded), label: const Text('Find music')),
          ]),
        ),
    ]);
  }
}
