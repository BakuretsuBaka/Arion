import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart' show songCount;

import '../../services/library.dart';
import '../../services/player.dart';
import '../collection_page.dart';
import '../widgets/artwork.dart';
import 'empty_library.dart';

class AlbumsTab extends StatelessWidget {
  const AlbumsTab({super.key, required this.onGoOnline, this.artists = false});
  final VoidCallback onGoOnline;
  final bool artists;

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    if (lib.tracks.isEmpty) return EmptyLibrary(onGoOnline: onGoOnline);

    final artistItems = artists ? lib.artists : const <Artist>[];
    final albumItems = artists ? const <Album>[] : lib.albums;

    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 210, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 0.78),
      itemCount: artists ? artistItems.length : albumItems.length,
      itemBuilder: (context, i) {
        final artist = artists ? artistItems[i] : null;
        final album = artists ? null : albumItems[i];
        final name = artist?.name ?? album!.name;
        final tracks = artist?.tracks ?? album!.tracks;
        final sub = artists ? songCount(tracks.length) : album!.artist;
        final art = artist?.artBytes ?? album?.artBytes;
        final url = artist?.artUrl ?? album?.artUrl;
        final file = artist?.artPath ?? album?.artPath;
        return InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => CollectionPage(
                    title: name, subtitle: sub, tracks: tracks, artBytes: art, artUrl: url, artPath: file, isAlbum: !artists,
                    artistName: artists ? name : null,
                    icon: artists ? Icons.person_rounded : Icons.album_rounded)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Stack(children: [
              if (artists)
                ArtistArtwork(name: name, file: file, bytes: art, url: url)
              else
                Artwork(file: file, bytes: art, url: url, radius: 20, icon: Icons.album_rounded),
              Positioned(
                left: 8,
                bottom: 8,
                child: IconButton.filled(
                  style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                  onPressed: () => player.playQueue(tracks),
                  icon: const Icon(Icons.play_arrow_rounded),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ]),
        );
      },
    );
  }
}
