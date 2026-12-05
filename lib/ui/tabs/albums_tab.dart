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

    final items = artists
        ? [for (final a in lib.artists) (a.name, songCount(a.tracks.length), a.tracks, a.artBytes, a.artUrl)]
        : [for (final a in lib.albums) (a.name, a.artist, a.tracks, a.artBytes, a.artUrl)];

    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 210, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 0.78),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final (name, sub, tracks, art, url) = items[i];
        return InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => CollectionPage(
                    title: name, subtitle: sub, tracks: tracks, artBytes: art, artUrl: url, isAlbum: !artists,
                    artistName: artists ? name : null,
                    icon: artists ? Icons.person_rounded : Icons.album_rounded)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Stack(children: [
              if (artists)
                ArtistArtwork(name: name, bytes: art, url: url)
              else
                Artwork(bytes: art, url: url, radius: 20, icon: Icons.album_rounded),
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
