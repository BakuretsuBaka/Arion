import 'package:flutter/material.dart';

/// The shuffle arrows; with a sparkle for smart shuffle.
class ShuffleIcon extends StatelessWidget {
  const ShuffleIcon({super.key, required this.smart, this.color});
  final bool smart;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final arrows = Icon(Icons.shuffle_rounded, color: color);
    if (!smart) return arrows;
    final size = IconTheme.of(context).size ?? 24;
    return Stack(clipBehavior: Clip.none, children: [
      arrows,
      Positioned(right: -size * 0.2, top: -size * 0.2, child: Icon(Icons.auto_awesome_rounded, size: size * 0.55, color: color)),
    ]);
  }
}
