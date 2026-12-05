import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/artist_images.dart';

class Artwork extends StatelessWidget {
  const Artwork({super.key, this.bytes, this.url, this.file, this.size, this.radius = 12, this.icon = Icons.music_note_rounded});

  final Uint8List? bytes;
  final String? url;

  /// A picture on disk (takes precedence).
  final String? file;
  final double? size;
  final double radius;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: LayoutBuilder(
        builder: (context, c) => Icon(icon,
            size: (c.biggest.shortestSide.isFinite ? c.biggest.shortestSide : 48) * 0.42, color: scheme.onSurfaceVariant),
      ),
    );
    Widget child;
    if (file != null) {
      child = Image.file(File(file!), fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => placeholder);
    } else if (bytes != null) {
      child = Image.memory(bytes!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => placeholder);
    } else if (url != null) {
      child = Image.network(url!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => placeholder);
    } else {
      child = placeholder;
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
