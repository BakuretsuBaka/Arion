import 'dart:typed_data';

import 'package:flutter/material.dart';

class Artwork extends StatelessWidget {
  const Artwork({super.key, this.bytes, this.url, this.size, this.radius = 12, this.icon = Icons.music_note_rounded});

  final Uint8List? bytes;
  final String? url;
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
            size: (c.biggest.shortestSide.isFinite ? c.biggest.shortestSide : 48) * 0.42, color: scheme.primary),
      ),
    );
    Widget child;
    if (bytes != null) {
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
