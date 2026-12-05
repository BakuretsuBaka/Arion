import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/library.dart';
import '../../services/player.dart';
import '../../services/user_library.dart' show UserLibrary;
import '../collection_page.dart';
import '../widgets/track_actions.dart' show showTrackActions;
import '../widgets/artwork.dart';
import 'empty_library.dart';

class ForYouTab extends StatelessWidget {
  const ForYouTab({super.key, required this.onGoOnline});
  final VoidCallback onGoOnline;

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final user = context.watch<UserLibrary>();
    // Local songs carry their cover in memory only; take it from the library.
    final played = [for (final t in user.recent) lib.byId(t.id) ?? t];
    if (lib.tracks.isEmpty && played.isEmpty) return EmptyLibrary(onGoOnline: onGoOnline);

    final recent = lib.sorted(SongSort.recentlyAdded).take(12).toList();
    final rnd = Random(DateTime.now().day);
    final albums = (lib.albums..shuffle(rnd)).take(6).toList();
    final artists = (lib.artists..shuffle(rnd)).take(10).toList();

    Widget heading(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
          child: Text(s, style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
        );

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(children: [
            Expanded(
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => player.playQueue(lib.tracks),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Play all'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => player.playQueue(lib.tracks, shuffled: true),
                icon: const Icon(Icons.shuffle_rounded),
                label: const Text('Shuffle play'),
              ),
            ),
          ]),
        ),
        if (played.isNotEmpty) ...[
          heading('Recently played'),
          SizedBox(
            height: 196,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: played.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (context, i) {
                final t = played[i];
                return SizedBox(
                  width: 140,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => player.playQueue(played, start: i),
                    onLongPress: () => showTrackActions(context, t),
                    onSecondaryTap: () => showTrackActions(context, t),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Artwork(bytes: t.artBytes, url: t.artUrl, size: 140, radius: 16),
                      const SizedBox(height: 8),
                      Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(t.artist,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                    ]),
                  ),
                );
              },
            ),
          ),
        ],
        if (recent.isNotEmpty) heading('Recently added'),
        SizedBox(
          height: 150,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: recent.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, i) {
              final t = recent[i];
              return InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => player.playQueue(recent, start: i),
                child: SizedBox(
                  width: 280,
                  child: Stack(fit: StackFit.expand, children: [
                    Artwork(bytes: t.artBytes, url: t.artUrl, radius: 20),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        gradient: const LinearGradient(
                            begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87]),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                        Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70)),
                      ]),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
        if (albums.isNotEmpty) heading('Suggested albums'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 180, mainAxisSpacing: 12, crossAxisSpacing: 12),
            itemCount: albums.length,
            itemBuilder: (context, i) => InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CollectionPage(
                      title: albums[i].name,
                      subtitle: albums[i].artist,
                      tracks: albums[i].tracks,
                      artBytes: albums[i].artBytes,
                      artUrl: albums[i].artUrl,
                      isAlbum: true),
                ),
              ),
              child: Artwork(bytes: albums[i].artBytes, url: albums[i].artUrl, radius: 16, icon: Icons.album_rounded),
            ),
          ),
        ),
        if (artists.isNotEmpty) heading('Suggested artists'),
        SizedBox(
          height: 130,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: artists.length,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: (context, i) => InkWell(
              borderRadius: BorderRadius.circular(48),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CollectionPage(
                      title: artists[i].name,
                      subtitle: '${artists[i].albumCount} albums',
                      tracks: artists[i].tracks,
                      artBytes: artists[i].artBytes,
                      artUrl: artists[i].artUrl,
                      artistName: artists[i].name,
                      icon: Icons.person_rounded),
                ),
              ),
              child: SizedBox(
                width: 96,
                child: Column(children: [
                  ArtistArtwork(name: artists[i].name, bytes: artists[i].artBytes, url: artists[i].artUrl, size: 96),
                  const SizedBox(height: 6),
                  Text(artists[i].name,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
