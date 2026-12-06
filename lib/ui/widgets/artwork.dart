import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/artist_images.dart';
import '../../services/artwork_cache.dart';
import '../../services/settings.dart';

class Artwork extends StatelessWidget {
  const Artwork(
      {super.key, this.bytes, this.url, this.track, this.file, this.size, this.radius = 12, this.icon = Icons.music_note_rounded, this.name});

  final Uint8List? bytes;
  final String? url;
  final Track? track;

  /// A picture on disk (takes precedence).
  final String? file;
  final double? size;
  final double radius;
  final IconData icon;

  /// When set (radio stations), a missing picture becomes a coloured tile
  /// with this name on it instead of an icon.
  final String? name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = name != null && name!.trim().isNotEmpty ? NameTile(name: name!) : Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: LayoutBuilder(
        builder: (context, c) => Icon(icon,
            size: (c.biggest.shortestSide.isFinite ? c.biggest.shortestSide : 48) * 0.42, color: scheme.onSurfaceVariant),
      ),
    );
    final cache = context.watch<ArtworkCache?>();
    final offline = context.select<SettingsService?, bool>((s) => s?.offlineMode ?? false);
    final embedded = track == null ? null : cache?.archivePathFor(track!);
    final cached = embedded ?? cache?.pathFor(url);
    Widget onlineCover() => url == null || offline
        ? placeholder
        : Image.network(url!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => placeholder);
    Widget child;
    final disk = file ?? embedded;
    if (disk != null) {
      child = Image.file(File(disk), fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => placeholder);
    } else if (bytes != null) {
      child = Image.memory(bytes!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => placeholder);
    } else if (cached != null) {
      child = Image.file(File(cached), fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => onlineCover());
    } else {
      child = onlineCover();
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(width: size, height: size, child: AspectRatio(aspectRatio: 1, child: child)),
    );
  }
}

/// A round artist picture: their photo (from YouTube Music, cached on disk)
/// when there is one, else the cover of one of their songs.
class ArtistArtwork extends StatelessWidget {
  const ArtistArtwork({super.key, required this.name, this.bytes, this.url, this.size});
  final String name;
  final Uint8List? bytes;
  final String? url;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final photo = context.watch<ArtistImageService>().pathFor(name);
    return ClipOval(
      child: Artwork(file: photo, bytes: photo == null ? bytes : null, url: photo == null ? url : null, size: size, radius: 0, icon: Icons.person_rounded),
    );
  }
}

/// A cover made from a name: a colour picked from the name, with the name
/// (or its initials, when small) on it.
class NameTile extends StatelessWidget {
  const NameTile({super.key, required this.name});
  final String name;

  static const _colors = [
    Color(0xFF8C1C13), Color(0xFF1E3A8A), Color(0xFF14532D), Color(0xFF6B21A8), Color(0xFF9A3412),
    Color(0xFF155E75), Color(0xFF831843), Color(0xFF3F3F46), Color(0xFF854D0E), Color(0xFF312E81),
  ];

  /// Same name, same colour (String.hashCode can differ between runs).
  static Color colorFor(String name) {
    var h = 0;
    for (final c in name.toLowerCase().codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return _colors[h % _colors.length];
  }

  static String initials(String name) {
    final words = name.trim().split(RegExp(r'[\s\-_.]+')).where((w) => w.isNotEmpty).toList();
    return words.take(2).map((w) => w.characters.first.toUpperCase()).join();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: colorFor(name),
      alignment: Alignment.center,
      child: LayoutBuilder(builder: (context, c) {
        final side = c.biggest.shortestSide.isFinite ? c.biggest.shortestSide : 140.0;
        final small = side < 80;
        return Padding(
          padding: EdgeInsets.all(side * 0.1),
          child: Text(
            small ? initials(name) : name.trim(),
            textAlign: TextAlign.center,
            maxLines: small ? 1 : 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              height: 1.1,
              fontSize: small ? side * 0.36 : side * 0.12,
            ),
          ),
        );
      }),
    );
  }
}
