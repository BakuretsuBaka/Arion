import 'package:flutter/material.dart';

import '../../sources/source.dart';
import '../../sources/youtube_music.dart';
import '../category_page.dart';

/// YouTube Music's moods and genres, as the Search page shows them before you
/// click the search bar. [fallback] until they are there, and if they can't be
/// read.
class BrowseCategories extends StatefulWidget {
  const BrowseCategories({super.key, required this.source, required this.fallback});

  final YouTubeMusicSource source;
  final Widget fallback;

  @override
  State<BrowseCategories> createState() => _BrowseCategoriesState();
}

class _BrowseCategoriesState extends State<BrowseCategories> {
  late List<DiscoverShelf> _shelves = widget.source.knownCategories ?? const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final shelves = await widget.source.categories();
      if (mounted) setState(() => _shelves = shelves);
    } catch (e) {
      debugPrint('Could not read moods and genres: ${e.runtimeType}');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_shelves.isEmpty) return widget.fallback;
    // Coloured tiles in an even grid, like Spotify's "Browse all".
    return CustomScrollView(
      slivers: [
        for (final shelf in _shelves) ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            sliver: SliverToBoxAdapter(
              child: Text(shelf.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220, mainAxisExtent: 84, mainAxisSpacing: 12, crossAxisSpacing: 12),
              itemCount: shelf.items.length,
              itemBuilder: (context, i) => _Tile(result: shelf.items[i], source: widget.source),
            ),
          ),
        ],
        const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.result, required this.source});

  final OnlineResult result;
  final YouTubeMusicSource source;

  /// The source's colour, rich and deep enough for white letters. Darkened
  /// yellow turns olive, so those lean to amber; greys get a cool tint so they
  /// don't look switched off.
  static Color colorOf(int? argb) {
    final hsl = HSLColor.fromColor(Color(argb ?? 0xFF777777));
    if (hsl.saturation < 0.12) return const HSLColor.fromAHSL(1, 218, 0.24, 0.38).toColor();
    final yellow = hsl.hue >= 38 && hsl.hue <= 70;
    final green = hsl.hue > 70 && hsl.hue < 170;
    return HSLColor.fromAHSL(1, yellow ? 32 : hsl.hue, yellow ? 0.82 : hsl.saturation.clamp(0.0, 0.70), yellow ? 0.40 : (green ? 0.32 : 0.44))
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final color = colorOf(YouTubeMusicSource.categoryColors[result.collectionId]);
    // Not Ink: it paints on the page behind, so tiles stayed visible over
    // other tabs when Genres did that. Each tile paints itself, with its own
    // Material on top for the touch ripple.
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [color, Color.lerp(color, Colors.black, 0.28)!]),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => CategoryPage(title: result.title, params: result.collectionId!, source: source))),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Align(
              alignment: Alignment.topLeft,
              child: Text(result.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.2, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ),
    );
  }
}
