import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/tr.dart';
import '../../services/genre_lookup.dart';
import '../../services/library.dart';
import '../../services/user_library.dart';
import '../collection_page.dart';
import '../playlist_actions.dart' show EditableGenreCover;
import '../widgets/open_once.dart';
import 'empty_library.dart';

/// Your songs grouped by genre, as tiles like Spotify's browse page.
class GenresTab extends StatefulWidget {
  const GenresTab({super.key, required this.onGoOnline, this.query = ''});
  final VoidCallback onGoOnline;
  final String query;

  @override
  State<GenresTab> createState() => _GenresTabState();
}

class _GenresTabState extends State<GenresTab> {
  int _asked = -1;

  /// A colour of its own for each genre, the same every time.
  static Color colorOf(String name) {
    var hash = 0;
    for (final unit in name.toLowerCase().codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return HSLColor.fromAHSL(1, (hash % 360).toDouble(), 0.55, 0.36).toColor();
  }

  /// A tile's text over the picture chosen for the genre, darkened so the name
  /// stays readable. The tile's own Material paints it, so it leaves with its
  /// tab.
  static Widget _onPicture(String? picture, Widget child) => picture == null
      ? child
      : Ink(
          decoration: BoxDecoration(
            image: DecorationImage(
              image: FileImage(File(picture)),
              fit: BoxFit.cover,
              colorFilter: const ColorFilter.mode(Colors.black38, BlendMode.darken),
              onError: (_, _) {},
            ),
          ),
          child: child,
        );

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final user = context.watch<UserLibrary?>();
    final scheme = Theme.of(context).colorScheme;
    if (lib.tracks.isEmpty) return EmptyLibrary(onGoOnline: widget.onGoOnline);
    final lookup = GenreLookup.shared;
    // Songs without a genre are looked up in the background; asked again
    // when songs were added.
    if (_asked != lib.tracks.length) {
      _asked = lib.tracks.length;
      lookup?.want(lib.tracks);
    }
    final q = widget.query.trim().toLowerCase();
    final genres = [for (final g in lib.genres) if (q.isEmpty || g.name.toLowerCase().contains(q)) g];
    // With none to show yet, any lookup is news; beside the others only a
    // big one is.
    final waiting = lookup?.firstTime ?? 0;
    final note = waiting >= (genres.isEmpty ? 1 : GenreLookup.worthTelling) ? tr('Finding genres for your songs…') : null;

    if (genres.isEmpty) {
      return Center(
        child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        note ?? tr(q.isEmpty ? 'No genres yet. Arion looks them up for your songs in the background.' : 'No genres found'),
        textAlign: TextAlign.center,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
    ),
  );
}
return Column(
  children: [
    if (note != null)
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Row(children: [
          const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Text(note, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
        ]),
      ),
    Expanded(
      child: GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 260,
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 1.7,
        ),
        itemCount: genres.length,
        itemBuilder: (context, i) {
          final g = genres[i];
          final picture = user?.coverPath(genreCoverKey(g.name));
          // Material, not Ink: an Ink paints on the page behind, so it
          // stayed visible over other tabs.
          return Material(
            color: colorOf(g.name),
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => openOnce(
                Navigator.of(context),
                'genre:${g.name.toLowerCase()}',
                (_) => CollectionPage(
                  title: g.name,
                  subtitle: songCountText(g.tracks.length),
                  tracks: g.tracks,
                  generated: true,
                  icon: Icons.category_rounded,
                  cover: EditableGenreCover(genre: g.name, tracks: g.tracks),
                ),
              ),
              child: _onPicture(
                picture,
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        g.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                      const Spacer(),
                      Text(songCountText(g.tracks.length), style: const TextStyle(color: Colors.white70, fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
          ),
        ),
      ],
    );
  }
}
